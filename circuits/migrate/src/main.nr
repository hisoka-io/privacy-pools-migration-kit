// Migration statement for a Privacy Pools v1 note (privacy-pools-core df4bf730, circuits/commitment.circom and
// circuits/merkleTree.circom). The prover knows the preimage of a v1 commitment that sits in a frozen snapshot of the
// old state tree and whose label sits in the association-set tree, and binds the old nullifier hash and the full value
// to a fresh commitment for the new pool. Poseidon is circomlib's (noir-lang/poseidon, bn254 hash_1..3).
use poseidon::poseidon::bn254::{hash_1, hash_2, hash_3};

pub global MAX_DEPTH: u32 = 32;

// LeanIMT inclusion with the v1 circuit's semantics: the index is read as 32 bits, a zero sibling passes the node up
// unhashed, otherwise parent = Poseidon(left, right) ordered by the index bit. The pair is selected before the single
// hash because constrained Noir evaluates both arms of an `if`.
pub fn lean_imt_root(leaf: Field, index: Field, siblings: [Field; MAX_DEPTH]) -> Field {
    let bits: [bool; MAX_DEPTH] = index.to_le_bits();
    let mut node = leaf;
    for i in 0..MAX_DEPTH {
        let sibling = siblings[i];
        let (left, right) = if bits[i] {
            (sibling, node)
        } else {
            (node, sibling)
        };
        let hashed = hash_2([left, right]);
        node = if sibling == 0 { node } else { hashed };
    }
    node
}

pub fn commitment(value: Field, label: Field, nullifier: Field, secret: Field) -> Field {
    hash_3([value, label, hash_2([nullifier, secret])])
}

fn main(
    old_state_root: pub Field,
    asp_root: pub Field,
    old_nullifier_hash: pub Field,
    value: pub Field,
    new_commitment: pub Field,
    label: Field,
    nullifier: Field,
    secret: Field,
    state_index: Field,
    state_siblings: [Field; MAX_DEPTH],
    asp_index: Field,
    asp_siblings: [Field; MAX_DEPTH],
    new_nullifier: Field,
    new_secret: Field,
) {
    value.assert_max_bit_size::<128>();

    let old_commitment = commitment(value, label, nullifier, secret);
    assert(lean_imt_root(old_commitment, state_index, state_siblings) == old_state_root);
    assert(lean_imt_root(label, asp_index, asp_siblings) == asp_root);
    assert(hash_1([nullifier]) == old_nullifier_hash);

    assert(new_nullifier != nullifier);
    assert(commitment(value, label, new_nullifier, new_secret) == new_commitment);
}

#[test]
fn poseidon_matches_circomlib() {
    assert(
        hash_1([1])
            == 18586133768512220936620570745912940619677854269274689475585506675881198879027,
    );
    assert(
        hash_2([1, 2])
            == 7853200120776062878684798364095072458815029376092732009249414926327459813530,
    );
    assert(
        hash_3([1, 2, 3])
            == 6542985608222806190361240322586112750744169038454362455181422643027100751666,
    );
}

// Known answer from poseidon-lite 0.3.0 (circomlib parameters), the library the v1 SDK uses:
// PoseidonT4(value, label, PoseidonT3(nullifier, secret)) for (1e18, 777, 111, 222). Pins the v1 field order.
#[test]
fn commitment_matches_v1_order() {
    assert(
        hash_2([111, 222])
            == 20595346326572914964186581639484694308224330290454662633399973481953444150659,
    );
    assert(
        commitment(1000000000000000000, 777, 111, 222)
            == 4100081289541273281907544688188181732740242275514006481331851975856266788120,
    );
}

#[test]
fn lean_imt_three_leaves() {
    // Tree [a, b, c]: root = H(H(a, b), c); c's path has sibling H(a, b) at level 1 and zero at level 0.
    let (a, b, c) = (11, 22, 33);
    let ab = hash_2([a, b]);
    let root = hash_2([ab, c]);
    let mut s = [0; MAX_DEPTH];
    s[0] = b;
    s[1] = c;
    assert(lean_imt_root(a, 0, s) == root);
    let mut sc = [0; MAX_DEPTH];
    sc[1] = ab;
    assert(lean_imt_root(c, 2, sc) == root);
}

struct Witness {
    old_state_root: Field,
    asp_root: Field,
    old_nullifier_hash: Field,
    value: Field,
    new_commitment: Field,
    label: Field,
    nullifier: Field,
    secret: Field,
    state_index: Field,
    state_siblings: [Field; MAX_DEPTH],
    asp_index: Field,
    asp_siblings: [Field; MAX_DEPTH],
    new_nullifier: Field,
    new_secret: Field,
}

// A valid witness: the note is leaf 2 of a 3-leaf state tree, its label is leaf 1 of a 2-leaf association set.
fn valid() -> Witness {
    let (value, label, nullifier, secret) = (1000000000000000000, 777, 111, 222);
    let (new_nullifier, new_secret) = (333, 444);
    let leaf = commitment(value, label, nullifier, secret);
    let (a, b) = (5, 6);
    let ab = hash_2([a, b]);
    let mut state_siblings = [0; MAX_DEPTH];
    state_siblings[1] = ab;
    let mut asp_siblings = [0; MAX_DEPTH];
    asp_siblings[0] = 999;
    Witness {
        old_state_root: hash_2([ab, leaf]),
        asp_root: hash_2([999, label]),
        old_nullifier_hash: hash_1([nullifier]),
        value,
        new_commitment: commitment(value, label, new_nullifier, new_secret),
        label,
        nullifier,
        secret,
        state_index: 2,
        state_siblings,
        asp_index: 1,
        asp_siblings,
        new_nullifier,
        new_secret,
    }
}

fn run(w: Witness) {
    main(
        w.old_state_root,
        w.asp_root,
        w.old_nullifier_hash,
        w.value,
        w.new_commitment,
        w.label,
        w.nullifier,
        w.secret,
        w.state_index,
        w.state_siblings,
        w.asp_index,
        w.asp_siblings,
        w.new_nullifier,
        w.new_secret,
    );
}

#[test]
fn accepts_valid_witness() {
    run(valid());
}

#[test(should_fail)]
fn rejects_wrong_state_root() {
    let mut w = valid();
    w.old_state_root += 1;
    run(w);
}

// Bit 1 of the index orders a real sibling, so flipping it changes the root. Bit 0 sits on a level with a zero
// sibling and is free, as in the v1 circuit; the v1 nullifier hash does not include the index, so that is harmless.
#[test(should_fail)]
fn rejects_wrong_state_index() {
    let mut w = valid();
    w.state_index = 0;
    run(w);
}

#[test]
fn index_bit_on_passthrough_level_is_free() {
    let mut w = valid();
    w.state_index = 3;
    run(w);
}

#[test(should_fail)]
fn rejects_label_outside_association_set() {
    let mut w = valid();
    w.asp_root = hash_2([999, 778]);
    run(w);
}

#[test(should_fail)]
fn rejects_wrong_nullifier_hash() {
    let mut w = valid();
    w.old_nullifier_hash = hash_1([w.nullifier + 1]);
    run(w);
}

#[test(should_fail)]
fn rejects_value_change() {
    let mut w = valid();
    w.new_commitment = commitment(w.value + 1, w.label, w.new_nullifier, w.new_secret);
    run(w);
}

#[test(should_fail)]
fn rejects_label_change() {
    let mut w = valid();
    w.new_commitment = commitment(w.value, w.label + 1, w.new_nullifier, w.new_secret);
    run(w);
}

#[test(should_fail)]
fn rejects_reused_nullifier() {
    let mut w = valid();
    w.new_nullifier = w.nullifier;
    w.new_commitment = commitment(w.value, w.label, w.nullifier, w.new_secret);
    run(w);
}

#[test(should_fail)]
fn rejects_index_above_32_bits() {
    let mut w = valid();
    w.state_index = 2 + 4294967296;
    run(w);
}

// A value of 2^128 or more is refused even when the commitment matches it.
#[test(should_fail)]
fn rejects_value_above_128_bits() {
    let mut w = valid();
    let big = 340282366920938463463374607431768211456;
    let leaf = commitment(big, w.label, w.nullifier, w.secret);
    w.value = big;
    w.old_state_root = hash_2([w.state_siblings[1], leaf]);
    w.new_commitment = commitment(big, w.label, w.new_nullifier, w.new_secret);
    run(w);
}
