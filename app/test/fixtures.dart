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
// P2PKH and P2SH, from zeconnect's core/tests/vectors/ua-revisions.json.
const publicTestP2pkh = 'tmBGbGFCAGzzZKynp1TD1xVFnmLthXdapG6';
const publicTestP2sh = 't2873udJLJhQopbsYPZZv558cRNKmTQoqTa';
const publicMainP2pkh = 't1HxutHFt2Sejz7fs92wFVAbsFM7NDjsBG6';
const publicMainP2sh = 't3JevopkKaLy85HNJG8bqunxoPsQ5o8GRya';
const tex9 =
    'textest1pyysjzgfpyysjzgfpyysjzgfpyysjzgfxs8e2p';
const mainSapling4 =
    'zs1qszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgutvt7d';
const mainOrchardUa2 =
    'u1xsr8tnx5d2ayfzgp09e0x9tt3cyepx3yzsx4nrvv0wezkj4puc9g88pfhq2tswlu779spkwke8vzja6ymgafpqe20uwd7fn8dyvq2hpp';

// Sapling addresses, refused as payees since NU8 (ZIP 219):
// ZcashAddress::from_sapling(Test, [5; 43]) and [6; 43], bech32-encoded by an
// encoder that reproduces `sapling4` from [4; 43].
const sapling5 =
    'ztestsapling1q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2pg9q5zs2evkmgg';
const sapling6 =
    'ztestsapling1qcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvq3ek34';

// Orchard-only Unified Addresses for further payees: the construction
// `fixture_addresses` uses for `orchardUa2`, with Receiver::Orchard([4; 43]),
// [5; 43] and [6; 43] on the test network and [4; 43] on main. Only an
// Orchard receiver is payable (SPEC §8.6 `payable`, ZIP 219).
const orchardUa4 =
    'utest1523kueaeafz828u99ufhjg9jszcnstze8mp7m55jmrst4l8p3xasaysnepgpas2gw738zllugq4gp46recw5emw2vtdh0qh0jyqw7fpa';
const orchardUa5 =
    'utest132fpwkm9yr9s4dezfhnef867k5dhfdgj6mjmlzqkh737rdf8gr6p347nlwhuntr3ut2c88864dmaqaw6gusat2hzp44fxdrqxghtcaet';
const orchardUa6 =
    'utest19ktk8mkcld90hyhqzzgsu0twcgzfs4dh7pd0shqkqpek6swge5cy77wjgqkr7m70u607hmasqvpapwfeqkhl7jqrqlqmggarlcenvzj8';
const mainOrchardUa4 =
    'u1yr9rqq0zgtsssm5zlpmfet6z8486eslnvw0xkexueln0j8x5sr0d4hlhms2gkcs4kq5v6zm0k8lyzy84aus7w8qpt7x4ta6kgu2lspw8';

// Unified Addresses that are not payable since NU8 and one that is, on the
// test network: Receiver::Sapling([4; 43]) alone; P2PKH [4; 20] beside it;
// and Sapling [8; 43] beside Orchard [8; 43], which stays payable.
const saplingOnlyUa4 =
    'utest1wttpr834nllva66mkhxwc8lua3ja4lky52qxdxp3zprg6la2tn24g3a7gr7h5z589qg0acjlq6u68050hq006cskfuldcm555vr95nxt';
const p2pkhSaplingUa4 =
    'utest1fmc94snsf8f0w23a5wa83xyuzamvc9wkzlyp69drqa9a7hxclkeg5u2j7j6dffm0d0ackqvfww9qwlnu47emkc8cp5sy0vnxhwlxuc3jw88hxxczg84hnsl65h04qeye7792qhf64kp';
const saplingOrchardUa8 =
    'utest1wnp62vz2sgw54rtvq4mpglg8aehjavva4f8udh3zhn852ykmy3r9mrvtzq52vyrh3ythz7m0z876g0yw2k435trekyg454ghea66rsw29afjn4n6m6fx8tz42hf7uuflmeqxmkvdcmyrt4pllhpwap9a38xskumt7vpt8j3g8ydlchmj';
