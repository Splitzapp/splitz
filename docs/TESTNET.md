# Try it on testnet

Pay a shared bill with free test coins. You need a 64-bit phone with
Android 11 or later.

1. **Install both apps:**
   [the test wallet](https://github.com/zeconnect/zeconnect-test-wallet/releases/download/testnet-1/zeconnect-test-wallet.apk)
   and
   [Splitz Testnet](https://github.com/Splitzapp/splitz/releases/download/testnet-1/splitz-testnet.apk).
   If Android asks, allow your browser to install apps.
2. **Make a wallet.** Open **zeconnect test**, tap **Get started** (tap again
   if nothing happens) and choose a passcode.
3. **Get coins.** Tap **Receive your first ZEC**, **Receive TAZ**, **Copy
   address**. Paste it at <https://faucet.testnet.valargroup.dev/> and
   request coins. When they show on Home, wait 5 minutes more.
4. **Connect.** Open **Splitz Testnet**, tap **Connect Zcash wallet**, then
   **zeconnect test wallet**, and tap **Approve** in the wallet. On Android 13
   and earlier both apps show a code instead: if it is the same, tap **The codes
   match** in both.
5. **Make a bill for two people: you and Bob.** Bob is made up, so you need only
   this phone. In Splitz, tap **Start a bill**, enter Trip, your name and USD, and
   tap **Create bill**. Tap the add-person icon, enter Bob and tap **Add**. When
   Splitz asks how Bob is paid, paste your own wallet address again, so the coins
   come back to you. Tap **Save**.
6. **Add an expense.** Bob paid $60 for dinner for both of you, so you owe him $30.
   Tap **Add expense**, enter Dinner and 60, choose Bob under **Paid by**, and tap
   **Add**. Then open the ⋯ menu and tap **Close for settling**.
7. **Pay Bob.** Tap **Settle up**, then **Review payment**, and in the wallet
   **Approve and send**. Back in Splitz, tap **Confirm for Bob**.

The bill now says "You owe nothing on this bill."

**"Insufficient balance"?** The coins need more time. Wait a few minutes and tap **Try
again**.

**Note**

- The wallet is an unofficial Vizor wallet. Never enter the recovery phrase of
  a real one.
- "ZEC" on a screen means test coins.
- The faucet is not ours. It sees your IP address and test address, and pays
  each IP address once every 24 hours.
