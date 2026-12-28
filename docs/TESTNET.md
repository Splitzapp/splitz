# Try it on testnet

Pay a shared bill from a separate wallet app, with test coins that have no
value. You need an Android phone with Android 11 or later and a 64-bit ARM
processor.

Some screens say ZEC. On testnet that always means test coins (TAZ).

Two apps are used:

- **Splitz Testnet**: the bill app. It never holds keys.
- **zeconnect test**: the zeconnect test wallet, based on Vizor. It is
  unofficial and works on testnet only. Do not import a real wallet into it.

## 1. Make a wallet

1. On the phone, download and install both apps. Android may ask you to allow
   your browser to install apps.
   - [zeconnect test](https://github.com/zeconnect/zeconnect-test-wallet/releases/download/testnet-1/zeconnect-test-wallet.apk)
   - [Splitz Testnet](https://github.com/Splitzapp/splitz/releases/download/testnet-1/splitz-testnet.apk)
2. Open **zeconnect test** and tap **Get started**. If nothing happens, the
   app is still starting: tap again.
3. Choose a 6-digit passcode, twice.

## 2. Get test coins

1. On the wallet's Home, tap **Receive your first ZEC**, then **Receive TAZ**,
   then **Copy shielded address**.
2. Open <https://faucet.testnet.valargroup.dev/>, paste the address and request
   coins. It pays 0.125 TAZ, once per IP address every 24 hours. The faucet is
   not part of this project and sees your IP address beside the wallet address.
3. Wait until Home shows the amount, then a few minutes more. Received coins
   can be spent after 6 confirmations.

## 3. Connect Splitz to the wallet

1. Open **Splitz Testnet** and tap **Connect Zcash wallet**, then
   **zeconnect test wallet**.
2. The wallet opens, asks for your passcode if it is locked, and then asks
   "Connect Splitz to the test wallet?". Tap **Approve**.
3. Splitz comes back and shows "Post-quantum session" and "zeconnect test
   wallet connected". There is no code to type or scan.

On Android 13 and earlier, the phone cannot tell the wallet which app opened
it, so step 2 shows a 6-digit code instead of **Approve**. Splitz shows a code
too. If the two are the same, tap **The codes match** in both apps.

## 4. Make a bill

1. In the wallet, tap **Receive** and copy your shielded address again. For
   this test you pay yourself.
2. In Splitz, tap **Start a bill**. Fill in what it is for and your name, then
   tap **Create bill**.
3. Under People, tap **Add someone** and enter a name, for example Bob. Splitz
   asks how Bob is paid: paste the address and tap **Save**.
4. Tap **Add expense**. Enter what it was for and the amount, 2, choose Bob
   under **Paid by**, and tap **Add**.
5. Open the ⋯ menu and tap **Close for settling**.

## 5. Pay it

1. Tap **Settle up**, then **Review payment**.
2. The wallet opens and shows who asks, the amount, the address and the fee.
   Tap **Approve and send**.
3. The wallet shows "Sent!" and the transaction id. Tap **Done** and go back to
   Splitz.
4. Splitz lists the payment as unconfirmed. Bob has no phone on this bill, so
   you confirm for them: tap **Confirm for Bob**.
5. The bill says "You owe nothing on this bill."

## If something goes wrong

- **"Insufficient balance (have 0, …)" while Home shows coins:** they need more
  confirmations. Tap **Tell Splitz it cannot be paid**, wait a few minutes, and
  tap **Review payment** again. Nothing was sent.
- **You declined, or the wallet did not pay:** Settle up says why, and what you
  owe is unchanged. Tap **Review payment** to try again.
