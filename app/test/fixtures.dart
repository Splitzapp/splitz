// Test- and main-network addresses from `cargo run --example fixture_addresses` in ffi/.
// Regenerate rather than edit.
const orchardUa2 =
    'utest1dgxp9ecyjckf62qra442g6dhhsgn6eer85eje7d279zjnyawqmh8dp70lrx82advlw5es3d5c3meyh39rc50c55xyeh6clmugg5hgwga';
const orchardUa3 =
    'utest1hyrg6enrj07vzm93hj8r469gfgp29rvkwqpsk3q5x6e4s60ur266sdwtaweyqqzs8dt79lsewekfecgzpe59zr2p97e3nqllkq9syluc';
const sapling4 =
    'ztestsapling1qszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqg5u7gee';
const transparent7 =
    'tmAMWUnnjjpM7TDb81PykSxGJpThsw453ND';
const tex9 =
    'textest1pyysjzgfpyysjzgfpyysjzgfpyysjzgfxs8e2p';
const mainSapling4 =
    'zs1qszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgutvt7d';
const mainOrchardUa2 =
    'u1xsr8tnx5d2ayfzgp09e0x9tt3cyepx3yzsx4nrvv0wezkj4puc9g88pfhq2tswlu779spkwke8vzja6ymgafpqe20uwd7fn8dyvq2hpp';

// More payees for a settle-up split across requests: the construction above,
// ZcashAddress::from_sapling(Test, [5; 43]) and [6; 43], bech32-encoded by an
// encoder that reproduces `sapling4` from [4; 43]. `check_payee` accepts both
// (test/bill_settle_test.dart, the five-payee tests).
const sapling5 =
    'ztestsapling1q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2evkmgg';
const sapling6 =
    'ztestsapling1qcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvq3ek34';
