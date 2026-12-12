// 1Click's answers as captured
// (tools/contracts/fixtures/, written by splitz_host
// `tool/oneclick_live.dart capture`). Generated, not edited; the token list
// keeps only the ZEC and USDC listings.
//
//   python3 tool/swap_fixtures.py > test/swap_fixtures.dart

/// `GET /v0/tokens`: every ZEC and USDC listing, in the provider's order.
const tokensBody = r'''[
 {
  "assetId": "nep141:17208628f84f5d6ad33f0da3bbbeb27ffcb398eac501a31bd6ad2011e36133a1",
  "decimals": 6,
  "blockchain": "near",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "17208628f84f5d6ad33f0da3bbbeb27ffcb398eac501a31bd6ad2011e36133a1",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep141:zec.omft.near",
  "decimals": 8,
  "blockchain": "zec",
  "symbol": "ZEC",
  "price": 1520.23,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "coingeckoId": "zcash"
 },
 {
  "assetId": "nep141:eth-0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48.omft.near",
  "decimals": 6,
  "blockchain": "eth",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep141:arb-0xaf88d065e77c8cc2239327c5edb3a432268e5831.omft.near",
  "decimals": 6,
  "blockchain": "arb",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0xaf88d065e77c8cc2239327c5edb3a432268e5831",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep141:base-0x833589fcd6edb6e08f4c7c32d4f71b54bda02913.omft.near",
  "decimals": 6,
  "blockchain": "base",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0x833589fcd6edb6e08f4c7c32d4f71b54bda02913",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep141:sol-5ce3bf3a31af18be40ba30f721101b4341690186.omft.near",
  "decimals": 6,
  "blockchain": "sol",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep141:gnosis-0x2a22f9c3b484c3629090feed35f17ff8f88f76f0.omft.near",
  "decimals": 6,
  "blockchain": "gnosis",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0x2a22f9c3b484c3629090feed35f17ff8f88f76f0",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep245:v2_1.omni.hot.tg:137_qiStmoQJDQPTebaPjgx5VBxZv6L",
  "decimals": 6,
  "blockchain": "pol",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0x3c499c542cef5e3811e1192ce70d8cc03d5c3359",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep245:v2_1.omni.hot.tg:56_2w93GqMcEmQFDru84j3HZZWt557r",
  "decimals": 18,
  "blockchain": "bsc",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0x8ac76a51cc950d9822d68b83fe1ad97b32cd580d",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep141:aptos-34ee497f210c5a511e8d5b53bc56d75b63612bb5.omft.near",
  "decimals": 6,
  "blockchain": "aptos",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0xbae207659db88bea0cbead6da0ed00aac12edcdda169e591cd41c94180b46f3b",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep245:v2_1.omni.hot.tg:10_A2ewyUyDp6qsue1jqZsGypkCxRJ",
  "decimals": 6,
  "blockchain": "op",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0x0b2c639c533813f4aa9d7837caf62653d097ff85",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep245:v2_1.omni.hot.tg:43114_3atVJH3r5c4GqiSYmg9fECvjc47o",
  "decimals": 6,
  "blockchain": "avax",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0xb97ef9ef8734c71904d8002f8b6bc66dd9c48a6e",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep141:sui-c1b81ecaf27933252d31a963bc5e9458f13c18ce.omft.near",
  "decimals": 6,
  "blockchain": "sui",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0xdba34672e30cb065b1f93e3ab55318768fd6fef66c15942c9f7cb846e2f900e7::usdc::USDC",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep245:v2_1.omni.hot.tg:1100_111bzQBB65GxAPAVoxqmMcgYo5oS3txhqs1Uh1cgahKQUeTUq1TJu",
  "decimals": 7,
  "blockchain": "stellar",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep245:v2_1.omni.hot.tg:143_2dmLwYWkCQKyTjeUPAsGJuiVLbFx",
  "decimals": 6,
  "blockchain": "monad",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0x754704bc059f8c67012fed69bc8a327a5aafb603",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "nep245:v2_1.omni.hot.tg:196_2dK9kLNR7Ekq7su8FxNGiUW3djTw",
  "decimals": 6,
  "blockchain": "xlayer",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0x74b7f16337b8972027f6196a17a631ac6de26d22",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "1cs_v1:sol:spl:A7bdiYdS5GjqGFtxf17ppRHtDKPkkRqbKtR27dxvQXaS",
  "decimals": 8,
  "blockchain": "sol",
  "symbol": "ZEC",
  "price": 1520.23,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "A7bdiYdS5GjqGFtxf17ppRHtDKPkkRqbKtR27dxvQXaS",
  "coingeckoId": "zcash"
 },
 {
  "assetId": "1cs_v1:starknet:erc20:0x05ce53b9b68fb8e9ecab9283a96d97948914733fd6ed8d9a53a276a419497841",
  "decimals": 8,
  "blockchain": "starknet",
  "symbol": "ZEC",
  "price": 1520.23,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0x05ce53b9b68fb8e9ecab9283a96d97948914733fd6ed8d9a53a276a419497841",
  "coingeckoId": "zcash"
 },
 {
  "assetId": "1cs_v1:aptos:aptos-fa:0x261c85bc1bb5acc3ffcf769530c732d4182c3bbd84936d427125fcd4732e9879",
  "decimals": 8,
  "blockchain": "aptos",
  "symbol": "ZEC",
  "price": 1520.23,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0x261c85bc1bb5acc3ffcf769530c732d4182c3bbd84936d427125fcd4732e9879",
  "coingeckoId": "zcash"
 },
 {
  "assetId": "1cs_v1:near:nep141:zec.omft.near",
  "decimals": 8,
  "blockchain": "near",
  "symbol": "ZEC",
  "price": 1520.23,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "zec.omft.near",
  "coingeckoId": "zcash"
 },
 {
  "assetId": "1cs_v1:hypercore:hip1:0x6d1e7cde53ba9467b783cb7c530ce054",
  "decimals": 8,
  "blockchain": "hypercore",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0x6d1e7cde53ba9467b783cb7c530ce054",
  "coingeckoId": "usd-coin"
 },
 {
  "assetId": "1cs_v1:hypercore:erc20:0xb88339CB7199b77E23DB6E890353E22632Ba630f",
  "decimals": 6,
  "blockchain": "hypercore",
  "symbol": "USDC",
  "price": 0.99991,
  "priceUpdatedAt": "2026-09-22T19:13:01.480Z",
  "contractAddress": "0xb88339CB7199b77E23DB6E890353E22632Ba630f",
  "coingeckoId": "usd-coin"
 }
]''';

/// `POST /v0/quote` with `dry: false`: a deposit address issued.
const quoteBody = r'''{
 "quote": {
  "amountIn": "1000000",
  "amountInFormatted": "0.01",
  "amountInUsd": "15.202300000000",
  "minAmountIn": "1000000",
  "amountOut": "15150548",
  "amountOutFormatted": "15.150548",
  "amountOutUsd": "15.149184450680",
  "minAmountOut": "14999042",
  "timeEstimate": 459,
  "refundFee": "32000",
  "withdrawFee": "2400",
  "deadline": "2026-09-25T19:23:37.694Z",
  "timeWhenInactive": "2026-09-25T19:23:37.694Z",
  "depositAddress": "t1eEvd4gkYDW8vUSbDxTe9VtarYFNdoB49q"
 },
 "quoteRequest": {
  "dry": false,
  "depositMode": "SIMPLE",
  "swapType": "EXACT_INPUT",
  "slippageTolerance": 100,
  "originAsset": "nep141:zec.omft.near",
  "depositType": "ORIGIN_CHAIN",
  "destinationAsset": "nep141:base-0x833589fcd6edb6e08f4c7c32d4f71b54bda02913.omft.near",
  "amount": "1000000",
  "refundTo": "t1Hsc1LR8yKnbbe3twRp88p6vFfC5t7DLbs",
  "refundType": "ORIGIN_CHAIN",
  "recipient": "0x1111111111111111111111111111111111111111",
  "recipientType": "DESTINATION_CHAIN",
  "deadline": "2026-09-22T19:23:37.694Z",
  "confidentiality": "public",
  "quoteWaitingTimeMs": 0,
  "insured": false,
  "appFees": [
   {
    "recipient": "5880ad2b362620fadf759cbceb1cd5737ce8c6ed7fb8e9942881e6731f9247dd",
    "fee": 20,
    "limitOrderId": null
   }
  ]
 },
 "signature": "ed25519:YZ4qv6ghHmYhnk7ewcrfeDpGDnPSruumYcGifHo29vEyht2TjZPik1xKKhmU2LXVjyz9Pzapi2sdo9tof6B5K89",
 "timestamp": "2026-09-22T19:13:37.880Z",
 "correlationId": "cc5357b2-3f85-47c9-a639-eef37519024f"
}''';

/// `GET /v0/status` for that deposit address.
const statusBody = r'''{
 "status": "PENDING_DEPOSIT",
 "updatedAt": "2026-09-22T19:13:38.271Z",
 "correlationId": "53e19503-d468-4ab5-bb32-8660f6283663",
 "swapDetails": {
  "depositedAmount": null,
  "depositedAmountUsd": null,
  "depositedAmountFormatted": null,
  "intentHashes": [],
  "nearTxHashes": [],
  "amountIn": null,
  "amountInFormatted": null,
  "amountInUsd": null,
  "amountOut": null,
  "amountOutFormatted": null,
  "amountOutUsd": null,
  "slippage": null,
  "refundedAmount": "0",
  "refundedAmountFormatted": "0",
  "refundedAmountUsd": "0",
  "refundReason": null,
  "refundFee": "32000",
  "withdrawFee": "2400",
  "originChainTxHashes": [],
  "destinationChainTxHashes": []
 },
 "quoteResponse": {
  "timestamp": "2026-09-22T19:13:37.880Z",
  "signature": "ed25519:YZ4qv6ghHmYhnk7ewcrfeDpGDnPSruumYcGifHo29vEyht2TjZPik1xKKhmU2LXVjyz9Pzapi2sdo9tof6B5K89",
  "quoteRequest": {
   "dry": false,
   "swapType": "EXACT_INPUT",
   "depositMode": "SIMPLE",
   "slippageTolerance": 100,
   "originAsset": "nep141:zec.omft.near",
   "depositType": "ORIGIN_CHAIN",
   "destinationAsset": "nep141:base-0x833589fcd6edb6e08f4c7c32d4f71b54bda02913.omft.near",
   "amount": "1000000",
   "refundTo": "t1Hsc1LR8yKnbbe3twRp88p6vFfC5t7DLbs",
   "refundType": "ORIGIN_CHAIN",
   "recipient": "0x1111111111111111111111111111111111111111",
   "recipientType": "DESTINATION_CHAIN",
   "deadline": "2026-09-22T19:23:37.694Z",
   "appFees": [
    {
     "limitOrderId": null,
     "recipient": "5880ad2b362620fadf759cbceb1cd5737ce8c6ed7fb8e9942881e6731f9247dd",
     "fee": 20
    }
   ],
   "virtualChainRecipient": null,
   "virtualChainRefundRecipient": null,
   "referral": null,
   "confidentiality": "public"
  },
  "quote": {
   "amountIn": "1000000",
   "amountInFormatted": "0.01",
   "amountInUsd": "15.202300000000",
   "minAmountIn": "1000000",
   "amountOut": "15150548",
   "amountOutFormatted": "15.150548",
   "amountOutUsd": "15.149184450680",
   "minAmountOut": "14999042",
   "timeWhenInactive": "2026-09-25T19:23:37.694Z",
   "depositAddress": "t1eEvd4gkYDW8vUSbDxTe9VtarYFNdoB49q",
   "deadline": "2026-09-25T19:23:37.694Z",
   "timeEstimate": 459,
   "refundFee": "32000",
   "withdrawFee": "2400"
  }
 }
}''';

/// `GET /v0/status` for an address the provider never issued (404).
const statusUnknownBody = r'''{
 "message": "Deposit address t1Hsc1LR8yKnbbe3twRp88p6vFfC5t7DLbs not found",
 "error": "Not Found",
 "statusCode": 404,
 "timestamp": "2026-09-22T19:13:39.189Z",
 "path": "/v0/status?depositAddress=t1Hsc1LR8yKnbbe3twRp88p6vFfC5t7DLbs"
}''';

/// `POST /v0/quote` missing a required field (400).
const quoteRefusedBody = r'''{
 "message": "slippageTolerance should not be empty,slippageTolerance must not be greater than 10000,slippageTolerance must not be less than 0,slippageTolerance must be an integer number",
 "error": "Bad Request",
 "statusCode": 400,
 "timestamp": "2026-09-22T19:13:39.696Z",
 "path": "/v0/quote"
}''';

/// The provider's 400 for a quote whose `refundTo` it cannot read, as it
/// answers `refundTo: "u1notanaddress"`.
const refundRefusedBody =
    r'''{"message":"refundTo is not valid","correlationId":"81cf3998-158d-4888-8e10-6edffa528236","timestamp":"2026-11-26T15:15:02.799Z","path":"/v0/quote"}''';
