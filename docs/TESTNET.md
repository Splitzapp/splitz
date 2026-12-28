# Try it on testnet

Pay a shared bill with free test coins. You need a phone with Android 11 or
later (64-bit ARM).

1. **Install both apps:**
   [the test wallet](https://github.com/zeconnect/zeconnect-test-wallet/releases/download/testnet-1/zeconnect-test-wallet.apk)
   and
   [Splitz Testnet](https://github.com/Splitzapp/splitz/releases/download/testnet-1/splitz-testnet.apk).
   If Android asks, allow your browser to install apps.
2. **Make a wallet.** Open **zeconnect test**, tap **Get started** (again if
   nothing happens) and choose a passcode.
3. **Get coins.** Tap **Receive your first ZEC**, **Receive TAZ**, **Copy
   shielded address**. Paste it at <https://faucet.testnet.valargroup.dev/> and
   request coins. When they show on Home, wait about 10 minutes more.
4. **Connect.** Open **Splitz Testnet**, tap **Connect Zcash wallet**, then
   **zeconnect test wallet**, and tap **Approve** in the wallet. On Android 13
   and earlier both apps show a code instead: if it is the same, tap **The codes
   match** in both.
5. **Make a bill.** In Splitz, tap **Start a bill**, fill it in and tap **Create
   bill**. Tap **Add someone**, enter Bob, paste your own wallet address as
   Bob's, and tap **Save**.
6. **Add what Bob paid.** Tap **Add expense**, enter dinner and 2, choose Bob
   under **Paid by**, and tap **Add**. Then open the ⋯ menu and tap **Close for
   settling**.
7. **Pay.** Tap **Settle up**, then **Review payment**, and in the wallet
   **Approve and send**. Back in Splitz, tap **Confirm for Bob**.

The bill now says "You owe nothing on this bill."

**"Insufficient balance"?** The coins need more time. Tap **Tell Splitz it
cannot be paid**, wait a few minutes, and tap **Review payment** again.

**Good to know**

- The wallet is an unofficial Vizor wallet, not made by the Vizor team. Never
  enter the recovery phrase of a real wallet.
- Where a screen says ZEC, it means test coins (TAZ).
- The faucet is not ours. It sees your IP address beside your test address, and
  pays once every 24 hours.
