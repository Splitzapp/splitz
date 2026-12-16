/// USDC on each chain a payout may name (`usdcChains`, ui/payouts.dart), as
/// the CAIP-19 asset type a swap request carries (zeconnect SWAP §2 rule 3,
/// §2.1).
///
/// Chain ids: CAIP-2 with the Chain Agnostic namespace profiles (`solana`,
/// `stellar`, `sui`, `aptos`), SWAP §2.1 for `near`, and the `eip155` chain
/// ids of ethereum-lists/chains. Token ids: Circle's published USDC
/// addresses, except on Gnosis and BNB Chain, where Circle issues none, and
/// X Layer, where the swap provider carries only a bridged USDC beside
/// Circle's: there the bridged contract (`USDC.e` on Gnosis, 18 decimals on
/// BNB Chain, `0x74b7…6d22` on X Layer).
library;

import 'dart:convert';

const usdcAssetByChain = <String, String>{
  'aptos': 'aptos:1/aip21:0xbae207659db88bea0cbead6da0ed00aac12edcdda169e591cd41c94180b46f3b',
  'arb': 'eip155:42161/erc20:0xaf88d065e77c8cc2239327c5edb3a432268e5831',
  'avax': 'eip155:43114/erc20:0xb97ef9ef8734c71904d8002f8b6bc66dd9c48a6e',
  'base': 'eip155:8453/erc20:0x833589fcd6edb6e08f4c7c32d4f71b54bda02913',
  'bsc': 'eip155:56/erc20:0x8ac76a51cc950d9822d68b83fe1ad97b32cd580d',
  'eth': 'eip155:1/erc20:0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48',
  'gnosis': 'eip155:100/erc20:0x2a22f9c3b484c3629090feed35f17ff8f88f76f0',
  'monad': 'eip155:143/erc20:0x754704bc059f8c67012fed69bc8a327a5aafb603',
  'near': 'near:mainnet/nep141:17208628f84f5d6ad33f0da3bbbeb27ffcb398eac501a31bd6ad2011e36133a1',
  'op': 'eip155:10/erc20:0x0b2c639c533813f4aa9d7837caf62653d097ff85',
  'pol': 'eip155:137/erc20:0x3c499c542cef5e3811e1192ce70d8cc03d5c3359',
  'sol': 'solana:5eykt4UsFv8P8NJdTREpY1vzqKqZKvdp/token:EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v',
  'stellar': 'stellar:pubnet/asset:USDC-GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN',
  'sui': 'sui:mainnet/coin:0xdba34672e30cb065b1f93e3ab55318768fd6fef66c15942c9f7cb846e2f900e7%3A%3Ausdc%3A%3AUSDC',
  'xlayer': 'eip155:196/erc20:0x74b7f16337b8972027f6196a17a631ac6de26d22',
};

/// The payout chain whose USDC [asset] is, or null for an asset this table
/// does not hold.
String? usdcChainOf(String asset) {
  for (final e in usdcAssetByChain.entries) {
    if (e.value == asset) return e.key;
  }
  return null;
}

/// [s] as a CAIP-10 account_address writes it (zeconnect SWAP §2 rule 3):
/// each UTF-8 byte outside `[-.a-zA-Z0-9]` as `%` and two upper-case hex
/// digits (`_` as `%5F`), every other byte as itself.
String caipEscaped(String s) {
  final out = StringBuffer();
  for (final byte in utf8.encode(s)) {
    final plain = byte == 0x2D ||
        byte == 0x2E ||
        (byte >= 0x30 && byte <= 0x39) ||
        (byte >= 0x41 && byte <= 0x5A) ||
        (byte >= 0x61 && byte <= 0x7A);
    out.write(plain ? String.fromCharCode(byte) : '%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
  }
  return out.toString();
}

/// The CAIP-10 [recipient] with its escapes decoded, as the wallet pays it,
/// when every decoded character is printable ASCII; else as written, so a
/// decoded character cannot change how the line reads.
String caipShown(String recipient) {
  try {
    final decoded = Uri.decodeComponent(recipient);
    return decoded.codeUnits.every((c) => c >= 0x21 && c <= 0x7E) ? decoded : recipient;
  } on ArgumentError {
    return recipient;
  } on FormatException {
    return recipient;
  }
}
