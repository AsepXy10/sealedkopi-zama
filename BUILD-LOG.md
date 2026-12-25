# Build log

- 2026-12-17 — User switched Flap → Zama track. Read brief + Zama Season 6
  post (rules/judging/rewards) + docs.zama.org chains-and-rpc page.
  Zama Protocol confirmed live on BSC testnet (chain 97, testnet group):
  ACL 0x9Adac873Ae2f737AF011f0778305Cff0B220ac36, FHEVMExecutor
  0x24f6bBCd97E2FE90E43cb9C32B89A9828d8Ece08, KMSVerifier
  0x1F7CAD0c05fDED5F988683AdfDB4F242b310cdcB, inputVerifier
  0xDd378841F0125656b97818d9d371e1027Df4c424, protocolConfig
  0xC320dd3d4e15D8E4c20dff42fE09Aa936A88b3ED, relayer
  https://relayer.testnet.zama.org, gateway decryption
  0x5D8BD78e2ea6bbE41f26dFe9fdaEAa349e077478 / inputVerification
  0x483b9dE06E4E4C7D35CCf5837A1668487406D955. cUSDCMock (ERC-7984) also live
  on chain 97 per Zama post + competitor write-up.
- `@fhevm/solidity` 0.11.1 and 0.13.4 ship no BSC config (Ethereum/Polygon/
  Sepolia/Amoy/local only) and `@fhevm/sdk` 0.13.4 has no BSC chain
  definition → contract routes coprocessor config by chainid itself
  (97 BSC testnet / 31337 mock / 11155111 Sepolia).
- Version pair finding: solidity 0.11.1 + hardhat-plugin 0.4.2 fails
  `FHE.checkSignatures` in the mock (reproduced with a minimal 1-handle
  contract); solidity 0.13.4 + plugin 0.13.0-1 passes. Pinned the 0.13 pair.
- Contract + tests built fresh (concept reused from Flap SealedKopi,
  mechanism new): encrypted highest-bid/winner-index tracking, reveal of
  winner+price only, uniform deposit, two-stage delivery escrow.
  `npx hardhat test` → 4 passing (winner flow + conservation to zero,
  no-winner refunds, never-ship refund, guards incl. forged proof revert).
- BSC testnet RPCs unreachable from build VM (5 public endpoints, all
  timed out — same egress block as the Flap attempt). Deploy NOT executed;
  no contract address/tx hashes claimed. Fresh testnet keys in `.env`
  (chmod 600, gitignored); SELLER 0x7b81D00162240De7Fa2e7DE82D3621667E0FFE66
  needs ~0.7 tBNB from faucet, then `npm run demo:testnet` from a normal
  connection. Open question for the 22 Dec Zama workshop: whether the
  Hardhat plugin's encrypted-input/publicDecrypt helpers resolve the BSC
  chain config on a live network, or the demo needs a hand-defined
  `@fhevm/sdk` chain (addresses above are sufficient to define one).
- Left for submit: faucet → testnet demo → GitHub → host app page →
  X thread (@zama @BNBCHAIN #ZamaDeveloperProgram) → 3-min video →
  HackQuest Zama-track submit before 15 Jan 2027 23:59 UTC.
- 2026-12-19 — BSC testnet demo EXECUTED end-to-end from the user's PC
  after fixing the demo script for BSC: the Hardhat plugin hard-errors on
  unsupported networks, so the demo uses `@fhevm/sdk` directly with a
  hand-defined chain-97 config (official Zama testnet addresses above,
  relayer https://relayer.testnet.zama.org), runtime config set before
  init, and Sepolia `KMSGeneration` for key verification (shared testnet
  relayer/gateway). Demo amounts shrunk so ~0.001 tBNB covered gas; no
  mainnet BNB needed. Contract
  `0xd376C50A38e1932194C92337e1F5FfB14b6a0bBb` on chain 97; createLot
  block 149316343, 4 encrypted bids, requestReveal, settle block
  149316868, ship, confirmReceipt, all 5 claims done (final claim block
  149316898). Full hashes in `demo-output.json`.
- Left for submit: GitHub → host app page → X thread
  (@zama @BNBCHAIN #ZamaDeveloperProgram) → 3-min video → HackQuest
  Zama-track submit before 15 Jan 2027 23:59 UTC.
