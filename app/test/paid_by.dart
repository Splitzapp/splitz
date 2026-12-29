// How somebody added to a bill on screen is paid, for the flows that add
// them: `new_bill_flow.dart` here and the device tests' `addSomeoneShown`.

/// How somebody added on screen is paid.
sealed class PaidBy {
  const PaidBy();
}

/// A Zcash address; [public] ticks the box that a transparent one needs.
class PaidZec extends PaidBy {
  const PaidZec(this.address, {this.public = false});
  final String address;
  final bool public;
}

/// USDC on [chainLabel] (as the chain picker shows it) to [address].
class PaidUsdc extends PaidBy {
  const PaidUsdc(this.chainLabel, this.address);
  final String chainLabel;
  final String address;
}

/// Cash.
class PaidCash extends PaidBy {
  const PaidCash();
}
