/// The Zcash addresses this app has a wallet pay, and the person's choice to
/// use a public one.
library;

import 'package:splitz_core/splitz_core.dart' as protocol;

import '../ffi/zeconnect_ffi.dart';

/// What a payment to an address shows on the Zcash chain.
enum PayeeKind {
  /// A Unified Address with an Orchard receiver (SPEC §8.6 `payable`).
  shielded,

  /// A P2PKH or P2SH address: the address and the amount are public.
  public,
}

/// Shown beside an address that is [PayeeKind.public], where it is entered
/// and before it is paid (SPEC §9.1, §14.2).
const publicWords =
    'Public: anyone can see this address and the amount on the Zcash chain.';

/// Shown when a public address is entered and [PublicChoice] was not made.
const publicUnchosenWords =
    'That address is transparent, so payments to it are public. '
    'Tick the box under it to use it.';

/// The kind of [address], or null for one no payment is sent to: Sapling,
/// TEX, a Unified Address without an Orchard receiver, or no address at all.
/// Decided by its decoded receivers (SPEC §8.6), never by its prefix.
PayeeKind? payeeKind(String address) {
  try {
    final a = protocol.parseAddress(address);
    if (a.payable) return PayeeKind.shielded;
    return switch (a.kind) {
      protocol.AddressKind.p2pkh ||
      protocol.AddressKind.p2sh => PayeeKind.public,
      protocol.AddressKind.tex ||
      protocol.AddressKind.sapling ||
      protocol.AddressKind.unified => null,
    };
  } on protocol.SplitError {
    return null;
  }
}

/// Whether payments to [address] are public.
bool isPublicPayee(String address) => payeeKind(address) == PayeeKind.public;

/// A payment whose review said which payees are public: a debt on a bill, or
/// a direct payment read back from storage.
PaymentSpec reviewedPayment(String address, int zat, String? label) => PaymentSpec(
  address: address,
  amountZat: zat,
  label: label,
  transparent: isPublicPayee(address),
);

/// The person's choice to use one public address. It holds for that address
/// alone: another one typed in its place is asked about again.
class PublicChoice {
  String? _address;

  bool allows(String address) => _address != null && _address == address.trim();

  void set(String address, bool use) => _address = use ? address.trim() : null;
}
