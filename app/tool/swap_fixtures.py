"""Writes test/swap_fixtures.dart from the captured 1Click answers in
protocol/tools/contracts/fixtures.

    python3 tool/swap_fixtures.py > test/swap_fixtures.dart

SPLITZ_PROTOCOL overrides ../protocol.
"""
import json
import os
import sys

root = os.environ.get(
    'SPLITZ_PROTOCOL',
    os.path.join(os.path.dirname(__file__), '..', '..', 'protocol'),
)
F = os.path.join(root, 'tools', 'contracts', 'fixtures')


def load(name):
    with open(os.path.join(F, name)) as f:
        return json.load(f)


def lit(o):
    return "r'''" + json.dumps(o, indent=1) + "'''"


toks = [t for t in load('tokens.json') if t['symbol'] in ('ZEC', 'USDC')]
sys.stdout.write("""// 1Click's answers as captured
// (tools/contracts/fixtures/, written by splitz_host
// `tool/oneclick_live.dart capture`). Generated, not edited; the token list
// keeps only the ZEC and USDC listings.
//
//   python3 tool/swap_fixtures.py > test/swap_fixtures.dart

/// `GET /v0/tokens`: every ZEC and USDC listing, in the provider's order.
const tokensBody = %s;

/// `POST /v0/quote` with `dry: false`: a deposit address issued.
const quoteBody = %s;

/// `GET /v0/status` for that deposit address.
const statusBody = %s;

/// `GET /v0/status` for an address the provider never issued (404).
const statusUnknownBody = %s;

/// `POST /v0/quote` missing a required field (400).
const quoteRefusedBody = %s;

/// The provider's 400 for a quote whose `refundTo` it cannot read, as it
/// answers `refundTo: "u1notanaddress"`.
const refundRefusedBody =
    r'''{"message":"refundTo is not valid","correlationId":"81cf3998-158d-4888-8e10-6edffa528236","timestamp":"2026-11-26T15:15:02.799Z","path":"/v0/quote"}''';
""" % (lit(toks), lit(load('quote.json')), lit(load('status.json')),
       lit(load('status_unknown.json')), lit(load('quote_refused.json'))))
