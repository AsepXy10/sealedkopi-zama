# SealedKopi — Sealed-Bid Coffee Auctions with FHE-Encrypted Bids

**BNB Privacy Hackathon · Zama track (10,000 cUSDT, up to 5 winners) · deadline 15 Jan 2027 23:59 UTC**

A coffee-lot auction where your bid is encrypted for the entire auction —
and if you lose, it stays encrypted forever.

Temanggung, Central Java grows excellent coffee. Selling a lot by open
auction leaks every buyer's valuation to competitors; selling by chat leaks
it to the seller. A sealed bid is worth nothing once it's visible.
SealedKopi runs the auction on BNB Smart Chain with bids as Zama FHE
ciphertexts (`euint64`): the contract itself never sees an amount, yet it
still picks the winner on-chain.

## How it works

1. **Create lot.** Seller lists a structured lot (origin, weight, cupping
   score), a public reserve, a uniform deposit, and deadlines.
2. **Sealed bid.** Each bidder encrypts their bid (in wei) client-side with
   the Zama SDK and posts the ciphertext handle + the uniform deposit
   (identical for everyone, so deposit size leaks nothing; it also caps
   the bid). The contract updates the encrypted highest bid and encrypted
   winner index with `FHE.gt` / `FHE.select` — no amount, no ranking, no
   sniping, no last-second reaction to a rival's price.
3. **Reveal — winner and price only.** After the deadline, anyone marks
   the two result handles publicly decryptable. The KMS public decryption
   is verified on-chain with `FHE.checkSignatures`. Individual bids are
   never stored as separate handles, so **losing bids cannot be decrypted
   by anyone, ever** — there is no code path that reveals them.
4. **Refunds.** Losers pull their full deposit back; the winner's excess
   over the price returns immediately.
5. **Delivery escrow.** The price stays locked until the seller ships
   (tracking note on-chain) and the buyer confirms receipt. Seller never
   ships → winner refunded in full. Buyer never confirms → seller paid
   after the confirm deadline. No protocol fee, no admin, no cancel.

## What stays private, who sees what, how rules verify

| Information | During auction | After settle |
|---|---|---|
| Bid amounts | **Encrypted** (`euint64` handles only) | Winner's price public; **losers never revealed** |
| Who is winning | **Encrypted** (winner index is a ciphertext) | Winner address public |
| Deposit size | Uniform — leaks nothing | Uniform |
| Bidder identity | Wallet address only | Wallet address only |
| Lot, reserve, deadlines | Public | Public |

Anyone can verify: winner selection is deterministic FHE computation in
`bid()`, the decryption proof is KMS-signed and checked in `settle()`
(a forged cleartext reverts — covered by tests), and all payouts are
pull-based from `claimable` with exact conservation (contract drains to
zero in the end-to-end test).

**Honest limits:** participation is visible (addresses + timing), as with
any on-chain auction; the winning price becomes public at settlement
(that is what makes the sale enforceable); first-price, not Vickrey —
a second price would require decrypting a losing bid, which this design
refuses to do. Bids are capped by the uniform deposit.

## Zama Protocol on BSC testnet

The protocol is live on BNB Smart Chain testnet (chain 97). Because
`@fhevm/solidity` does not yet ship a BSC config, the contract routes its
coprocessor config by `block.chainid` using the official addresses from
[docs.zama.org](https://docs.zama.org/protocol/solidity-guides/foundry/reference/chains-and-rpc)
(testnet group, `bnb_smart_chain_testnet`): ACL
`0x9Adac873Ae2f737AF011f0778305Cff0B220ac36`, FHEVMExecutor
`0x24f6bBCd97E2FE90E43cb9C32B89A9828d8Ece08`, KMSVerifier
`0x1F7CAD0c05fDED5F988683AdfDB4F242b310cdcB`, relayer
`https://relayer.testnet.zama.org`. The same bytecode runs on the local
FHEVM mock (31337) for tests and Sepolia (11155111).

Stack note: `@fhevm/solidity@0.13.4` + `@fhevm/hardhat-plugin@0.13.0-1`
(the 0.11.1/0.4.2 pair fails `FHE.checkSignatures` in the mock — verified
with a minimal contract; the 0.13 pair passes).

## Run it

```bash
npm install
npm test        # Hardhat + FHEVM mock: 4 tests, full auction end-to-end
# BSC testnet demo (needs .env keys + a small tBNB balance on SELLER):
npm run demo:testnet
```

Keys: fresh testnet-only wallets in `.env` (chmod 600, gitignored). Fund
SELLER from the [BNB testnet faucet](https://www.bnbchain.org/en/testnet-faucet);
the demo funds four bidders and runs create → 4 encrypted bids → reveal →
settle → ship → confirm → claims, saving every tx hash to
`demo-output.json`.

## Live BSC testnet demo (2026-12-19)

Executed end-to-end on BNB Smart Chain testnet (chain 97). Contract:
[`0xd376C50A38e1932194C92337e1F5FfB14b6a0bBb`](https://testnet.bscscan.com/address/0xd376C50A38e1932194C92337e1F5FfB14b6a0bBb).
Four encrypted bids, winner+price-only reveal, settle, ship, confirm
receipt and all five claims completed; full tx hashes are in
`demo-output.json` (createLot block 149316343, settle block 149316868,
final claim block 149316898).

## Layout

- `contracts/SealedKopiZama.sol` — auction + FHE winner selection + escrow
- `test/sealedkopi.test.js` — winner/price-only reveal, no-winner refunds,
  never-ship refund, guards (double bid, wrong deposit, early reveal,
  forged settle proof)
- `scripts/demo.js` — one-command BSC testnet demo
- `app/index.html` — static app page
- `BUILD-LOG.md`, `DEMO-VIDEO-SCRIPT.md`
