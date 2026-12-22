//! The miner's own code against five real CSD blocks that were mined under the rules in force from
//! height 168,000: block header version 2, and a coinbase signature area of up to 256 bytes that
//! carries a root over the block's signatures.
//!
//! It takes the work the way a pool sends it, through the miner's own parser, and must arrive at the
//! hash and the nonce that the chain accepted. Needs no GPU and no network.
//!
//! Data: tests/pq_blocks.json (heights 168000, 168014, 168259, 168300 and 168301), read from the
//! public chain.
use csd_gpu_miner::backend::MiningBackend;
use csd_gpu_miner::backends::cpu::CpuBackend;
use csd_gpu_miner::coinbase::{build_coinbase_bytes, coinbase_txid, header_84, merkle_root_from_branch};
use csd_gpu_miner::sha256d_cpu::sha256d;
use csd_gpu_miner::stratum::mapping::{build_submit, compose_extranonce, notify_to_template, MappedJob};
use csd_gpu_miner::stratum::protocol::NotifyParams;
use serde_json::{json, Value};
use std::sync::atomic::AtomicBool;

fn blocks() -> Vec<Value> {
    serde_json::from_str::<Value>(include_str!("pq_blocks.json")).unwrap().as_array().unwrap().clone()
}
fn s(b: &Value, k: &str) -> String { b[k].as_str().unwrap().to_string() }
fn xn(b: &Value, k: &str) -> u32 { u32::from_le_bytes(hex::decode(s(b, k)).unwrap().try_into().unwrap()) }

// The nine wire parameters, through the miner's own parser.
fn map(b: &Value, version: &str, target: [u8; 32]) -> MappedJob {
    let params = json!(["job1", s(b, "prev_be"), s(b, "coinb1"), s(b, "coinb2"), b["branches"],
                        version, s(b, "nbits"), s(b, "ntime"), true]);
    let n = NotifyParams::parse(&params).expect("notify parses");
    notify_to_template(&n, &hex::decode(s(b, "xn1")).unwrap(), target).expect("notify maps")
}
fn header(b: &Value, m: &MappedJob, nonce: u32) -> [u8; 84] {
    let t = &m.template;
    let id = coinbase_txid(&t.coinbase_prefix, compose_extranonce(m.xn1_low, xn(b, "xn2")), &t.coinbase_suffix);
    let br: Vec<[u8; 32]> = t.merkle_branch.iter().map(|h| h.0).collect();
    header_84(t.version, &t.prev, &merkle_root_from_branch(id, &br, 0), t.time, t.bits, nonce)
}
fn target_from_bits(bits: u32) -> [u8; 32] {
    let (e, m) = ((bits >> 24) as usize, bits & 0x7f_ffff);
    let mut t = [0u8; 32];
    t[32 - e..32 - e + 3].copy_from_slice(&m.to_be_bytes()[1..]);
    t
}

#[test]
fn rebuilds_the_hash_of_real_blocks_from_the_fork() {
    let bs = blocks();
    assert_eq!(bs.len(), 5);
    for b in &bs {
        let nonce = b["nonce"].as_u64().unwrap() as u32;
        let m = map(b, &s(b, "version"), [0xff; 32]);
        assert_eq!(m.template.version, 2);
        assert_eq!(hex::encode(sha256d(&header(b, &m, nonce))), s(b, "hash"), "height {}", b["height"]);
        // control: with header version 1 the same work is another hash, so the version really is used
        let old = map(b, "00000001", [0xff; 32]);
        assert_ne!(hex::encode(sha256d(&header(b, &old, nonce))), s(b, "hash"));
        let sub = build_submit(xn(b, "xn2"), m.template.time, nonce);
        assert_eq!((sub.extranonce2_hex, sub.ntime_hex, sub.nonce_hex), (s(b, "xn2"), s(b, "ntime"), format!("{nonce:08x}")));
    }
}

#[test]
fn the_cpu_backend_finds_the_real_winning_nonce() {
    for b in &blocks() {
        let nonce = b["nonce"].as_u64().unwrap() as u32;
        let m = map(b, &s(b, "version"), [0; 32]);
        let (lo, hi) = (nonce.saturating_sub(300_000), nonce.saturating_add(5_000));
        let off = AtomicBool::new(false);
        let r = CpuBackend::new(4)
            .hash_range(header(b, &m, 0), target_from_bits(m.template.bits), lo, hi, &off, &off)
            .unwrap().expect("a nonce at the network target");
        assert_eq!((r.nonce, hex::encode(r.hash)), (nonce, s(b, "hash")), "height {}", b["height"]);
    }
}

#[test]
fn a_signature_area_of_256_bytes_is_kept_whole() {
    use sha2::{Digest, Sha256};
    // version, one input, the null outpoint, length 256, height, version byte, root, 207 own bytes, 8 extranonce bytes
    let mut pre = vec![1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0];
    pre.extend([0u8; 32]); pre.extend([0xff; 4]); pre.extend(256u64.to_le_bytes());
    pre.extend(200_000u64.to_le_bytes()); pre.push(1); pre.extend([0xab; 32]); pre.extend([0x5a; 207]);
    let suf = vec![0x11u8; 8 + 28 + 8];
    let b = json!({"prev_be": "00".repeat(32), "coinb1": hex::encode(&pre), "coinb2": hex::encode(&suf), "branches": [],
                   "nbits": "1a29a199", "ntime": "6b2a0000", "xn1": "01020304", "xn2": "05060708"});
    let m = map(&b, "00000002", [0xff; 32]);
    let x = compose_extranonce(m.xn1_low, xn(&b, "xn2"));
    let whole = build_coinbase_bytes(&m.template.coinbase_prefix, x, &m.template.coinbase_suffix);
    let mut want = pre.clone(); want.extend([1, 2, 3, 4, 5, 6, 7, 8]); want.extend(&suf);
    assert_eq!(whole, want);
    let d: [u8; 32] = Sha256::digest(Sha256::digest(&want)).into();
    assert_eq!(coinbase_txid(&m.template.coinbase_prefix, x, &m.template.coinbase_suffix), d);
}
