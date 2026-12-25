// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {FHE, euint64, externalEuint64, ebool} from "@fhevm/solidity/lib/FHE.sol";
import {CoprocessorConfig} from "@fhevm/solidity/lib/Impl.sol";

/// @title SealedKopiZama — sealed-bid coffee-lot auctions with FHE-encrypted bids
/// @notice BNB Privacy Hackathon, Zama track. Bids are euint64 ciphertexts for
/// the whole auction. The contract tracks the encrypted highest bid and the
/// encrypted winner index with FHE.gt / FHE.select, so no bid amount and no
/// ranking is ever visible on-chain. After the deadline anyone may mark the
/// two result handles publicly decryptable; the KMS decryption (winner index
/// + winning price only) is verified on-chain with FHE.checkSignatures.
/// Losing bids are never decrypted — there is no code path that can reveal
/// them. Payment stays in escrow until the seller ships (tracking note
/// on-chain) and the buyer confirms receipt; no shipment means a full
/// refund. No protocol fee, no admin.
///
/// @dev Coprocessor config: @fhevm/solidity 0.11.1 ships Ethereum/Sepolia/
/// local configs only, so this contract routes by chainid itself:
///  - 97    BNB Smart Chain testnet — Zama Protocol addresses from
///          docs.zama.org (testnet group, bnb_smart_chain_testnet)
///  - 31337 local Hardhat FHEVM mock (addresses from ZamaConfig local)
///  - 11155111 Sepolia (same addresses as ZamaConfig)
contract SealedKopiZama {
    enum Phase {
        Bidding,
        Revealing, // deadline passed, result handles marked decryptable
        Settled, // winner + price verified, escrow running
        Closed // fully paid out / refunded
    }

    struct Lot {
        address seller;
        string title; // e.g. "Temanggung Robusta, 60 kg, cupping 84"
        uint64 reserveWei; // public floor; bids must exceed it to win
        uint256 depositWei; // uniform deposit for every bidder (also bid cap)
        uint256 bidDeadline;
        uint256 shipWindow; // seconds after settle for seller to ship
        uint256 confirmWindow; // seconds after ship for buyer to confirm
        Phase phase;
        address[] bidders; // 1-indexed via winnerIdx; index 0 unused
        mapping(address => bool) hasBid;
        euint64 highestBid; // encrypted; starts at reserve
        euint64 winnerIdx; // encrypted; 0 = nobody above reserve yet
        address winner;
        uint64 priceWei;
        uint256 shipDeadline;
        uint256 confirmDeadline;
        string trackingNote;
        bool shipped;
    }

    uint256 public lotCount;
    mapping(uint256 => Lot) private _lots;
    mapping(address => uint256) public claimable;

    event LotCreated(uint256 indexed lotId, address indexed seller, string title, uint64 reserveWei, uint256 depositWei, uint256 bidDeadline);
    event BidPlaced(uint256 indexed lotId, address indexed bidder); // no amount, ever
    event RevealRequested(uint256 indexed lotId, bytes32 highestBidHandle, bytes32 winnerIdxHandle);
    event LotSettled(uint256 indexed lotId, address indexed winner, uint64 priceWei);
    event LotNoWinner(uint256 indexed lotId);
    event Shipped(uint256 indexed lotId, string trackingNote);
    event ReceiptConfirmed(uint256 indexed lotId);
    event EscrowReleased(uint256 indexed lotId, address indexed to, uint256 amountWei);
    event Claimed(address indexed who, uint256 amountWei);

    error WrongPhase();
    error DeadlinePassed();
    error DeadlineNotReached();
    error BadDeposit();
    error AlreadyBid();
    error NotSeller();
    error NotWinner();
    error NothingToClaim();
    error TransferFailed();
    error UnsupportedChain();

    constructor() {
        CoprocessorConfig memory cfg;
        if (block.chainid == 97) {
            // BNB Smart Chain testnet (Zama testnet group)
            cfg = CoprocessorConfig({
                ACLAddress: 0x9Adac873Ae2f737AF011f0778305Cff0B220ac36,
                CoprocessorAddress: 0x24f6bBCd97E2FE90E43cb9C32B89A9828d8Ece08,
                KMSVerifierAddress: 0x1F7CAD0c05fDED5F988683AdfDB4F242b310cdcB
            });
        } else if (block.chainid == 31337) {
            cfg = CoprocessorConfig({
                ACLAddress: 0x50157CFfD6bBFA2DECe204a89ec419c23ef5755D,
                CoprocessorAddress: 0xe3a9105a3a932253A70F126eb1E3b589C643dD24,
                KMSVerifierAddress: 0x901F8942346f7AB3a01F6D7613119Bca447Bb030
            });
        } else if (block.chainid == 11155111) {
            cfg = CoprocessorConfig({
                ACLAddress: 0xf0Ffdc93b7E186bC2f8CB3dAA75D86d1930A433D,
                CoprocessorAddress: 0x92C920834Ec8941d2C77D188936E1f7A6f49c127,
                KMSVerifierAddress: 0xbE0E383937d564D7FF0BC3b46c51f0bF8d5C311A
            });
        } else {
            revert UnsupportedChain();
        }
        FHE.setCoprocessor(cfg);
    }

    // ------------------------------------------------------------------ lots

    function createLot(
        string calldata title,
        uint64 reserveWei,
        uint256 depositWei,
        uint256 bidDuration,
        uint256 shipWindow,
        uint256 confirmWindow
    ) external returns (uint256 lotId) {
        require(depositWei > reserveWei, "deposit must exceed reserve");
        require(bidDuration > 0 && shipWindow > 0 && confirmWindow > 0, "zero window");
        lotId = ++lotCount;
        Lot storage lot = _lots[lotId];
        lot.seller = msg.sender;
        lot.title = title;
        lot.reserveWei = reserveWei;
        lot.depositWei = depositWei;
        lot.bidDeadline = block.timestamp + bidDuration;
        lot.shipWindow = shipWindow;
        lot.confirmWindow = confirmWindow;
        lot.phase = Phase.Bidding;
        lot.bidders.push(address(0)); // index 0 = no winner
        lot.highestBid = FHE.asEuint64(reserveWei);
        lot.winnerIdx = FHE.asEuint64(0);
        FHE.allowThis(lot.highestBid);
        FHE.allowThis(lot.winnerIdx);
        emit LotCreated(lotId, msg.sender, title, reserveWei, depositWei, lot.bidDeadline);
    }

    /// @notice Place a sealed bid. `encBid` is an euint64 of the bid in wei,
    /// encrypted client-side with the Zama SDK; the chain only ever sees the
    /// handle. The uniform deposit caps the bid: a bid above the deposit can
    /// win on paper but settlement reverts it to no-winner (price > deposit
    /// is rejected in settle), so honest bidders bid <= deposit.
    function bid(uint256 lotId, externalEuint64 encBid, bytes calldata inputProof) external payable {
        Lot storage lot = _lots[lotId];
        if (lot.phase != Phase.Bidding) revert WrongPhase();
        if (block.timestamp > lot.bidDeadline) revert DeadlinePassed();
        if (msg.value != lot.depositWei) revert BadDeposit();
        if (lot.hasBid[msg.sender]) revert AlreadyBid();
        lot.hasBid[msg.sender] = true;
        uint64 idx = uint64(lot.bidders.length);
        lot.bidders.push(msg.sender);

        euint64 amount = FHE.fromExternal(encBid, inputProof);
        ebool isHigher = FHE.gt(amount, lot.highestBid);
        lot.highestBid = FHE.select(isHigher, amount, lot.highestBid);
        lot.winnerIdx = FHE.select(isHigher, FHE.asEuint64(idx), lot.winnerIdx);
        FHE.allowThis(lot.highestBid);
        FHE.allowThis(lot.winnerIdx);
        emit BidPlaced(lotId, msg.sender);
    }

    // ---------------------------------------------------------------- reveal

    /// @notice After the deadline, mark ONLY the result handles (highest bid,
    /// winner index) publicly decryptable. Individual bids were never stored
    /// as separate handles, so losing amounts cannot be decrypted by anyone.
    function requestReveal(uint256 lotId) external {
        Lot storage lot = _lots[lotId];
        if (lot.phase != Phase.Bidding) revert WrongPhase();
        if (block.timestamp <= lot.bidDeadline) revert DeadlineNotReached();
        lot.phase = Phase.Revealing;
        FHE.makePubliclyDecryptable(lot.highestBid);
        FHE.makePubliclyDecryptable(lot.winnerIdx);
        emit RevealRequested(lotId, euint64.unwrap(lot.highestBid), euint64.unwrap(lot.winnerIdx));
    }

    /// @notice Submit the KMS public-decryption result. `cleartexts` is the
    /// ABI-encoded (uint64 priceWei, uint64 winnerIdx) in handle order
    /// [highestBid, winnerIdx]; `decryptionProof` is verified on-chain.
    function settle(uint256 lotId, bytes calldata cleartexts, bytes calldata decryptionProof) external {
        Lot storage lot = _lots[lotId];
        if (lot.phase != Phase.Revealing) revert WrongPhase();
        bytes32[] memory handles = new bytes32[](2);
        handles[0] = euint64.unwrap(lot.highestBid);
        handles[1] = euint64.unwrap(lot.winnerIdx);
        FHE.checkSignatures(handles, cleartexts, decryptionProof);
        (uint64 priceWei, uint64 winnerIdx) = abi.decode(cleartexts, (uint64, uint64));

        // Refund every loser in full (pull-based). Winner handled below.
        for (uint256 i = 1; i < lot.bidders.length; i++) {
            if (i != winnerIdx) claimable[lot.bidders[i]] += lot.depositWei;
        }

        if (winnerIdx == 0 || priceWei > lot.depositWei) {
            // Nobody beat the reserve (or winning bid exceeded its deposit):
            // everyone, including the nominal winner, is refunded.
            if (winnerIdx != 0) claimable[lot.bidders[winnerIdx]] += lot.depositWei;
            lot.phase = Phase.Closed;
            emit LotNoWinner(lotId);
            return;
        }

        lot.winner = lot.bidders[winnerIdx];
        lot.priceWei = priceWei;
        lot.phase = Phase.Settled;
        lot.shipDeadline = block.timestamp + lot.shipWindow;
        // Winner's excess over the price returns immediately; the price
        // stays locked in escrow until delivery resolves.
        claimable[lot.winner] += lot.depositWei - priceWei;
        emit LotSettled(lotId, lot.winner, priceWei);
    }

    // ---------------------------------------------------------------- escrow

    function ship(uint256 lotId, string calldata trackingNote) external {
        Lot storage lot = _lots[lotId];
        if (lot.phase != Phase.Settled || lot.shipped) revert WrongPhase();
        if (msg.sender != lot.seller) revert NotSeller();
        if (block.timestamp > lot.shipDeadline) revert DeadlinePassed();
        lot.shipped = true;
        lot.trackingNote = trackingNote;
        lot.confirmDeadline = block.timestamp + lot.confirmWindow;
        emit Shipped(lotId, trackingNote);
    }

    function confirmReceipt(uint256 lotId) external {
        Lot storage lot = _lots[lotId];
        if (lot.phase != Phase.Settled || !lot.shipped) revert WrongPhase();
        if (msg.sender != lot.winner) revert NotWinner();
        lot.phase = Phase.Closed;
        claimable[lot.seller] += lot.priceWei;
        emit ReceiptConfirmed(lotId);
        emit EscrowReleased(lotId, lot.seller, lot.priceWei);
    }

    /// @notice Resolve a stuck escrow: seller never shipped -> winner is
    /// refunded the price; buyer never confirmed -> seller is paid.
    function resolveTimeout(uint256 lotId) external {
        Lot storage lot = _lots[lotId];
        if (lot.phase != Phase.Settled) revert WrongPhase();
        if (!lot.shipped) {
            if (block.timestamp <= lot.shipDeadline) revert DeadlineNotReached();
            lot.phase = Phase.Closed;
            claimable[lot.winner] += lot.priceWei;
            emit EscrowReleased(lotId, lot.winner, lot.priceWei);
        } else {
            if (block.timestamp <= lot.confirmDeadline) revert DeadlineNotReached();
            lot.phase = Phase.Closed;
            claimable[lot.seller] += lot.priceWei;
            emit EscrowReleased(lotId, lot.seller, lot.priceWei);
        }
    }

    function claim() external {
        uint256 amount = claimable[msg.sender];
        if (amount == 0) revert NothingToClaim();
        claimable[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Claimed(msg.sender, amount);
    }

    // ----------------------------------------------------------------- views

    function getLot(uint256 lotId)
        external
        view
        returns (
            address seller,
            string memory title,
            uint64 reserveWei,
            uint256 depositWei,
            uint256 bidDeadline,
            Phase phase,
            uint256 bidderCount,
            address winner,
            uint64 priceWei,
            bool shipped,
            string memory trackingNote
        )
    {
        Lot storage lot = _lots[lotId];
        return (
            lot.seller,
            lot.title,
            lot.reserveWei,
            lot.depositWei,
            lot.bidDeadline,
            lot.phase,
            lot.bidders.length - 1,
            lot.winner,
            lot.priceWei,
            lot.shipped,
            lot.trackingNote
        );
    }

    /// @notice The two result handles, for the off-chain public decryption.
    function resultHandles(uint256 lotId) external view returns (bytes32 highestBidHandle, bytes32 winnerIdxHandle) {
        Lot storage lot = _lots[lotId];
        return (euint64.unwrap(lot.highestBid), euint64.unwrap(lot.winnerIdx));
    }
}
