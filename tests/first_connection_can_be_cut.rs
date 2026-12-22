//! The watchdog must be able to cut every connection that the miner makes.
//!
//! On Windows a clone of a socket that is made right after the connect can miss that the socket is
//! connected. It then answers "not connected" (10057) to a shutdown for as long as it lives. Up to
//! v0.2.4 the miner cut its connection through such a clone, so it could not leave a pool that had
//! gone silent.
//!
//! It is a race that Windows loses on a busy PC, for the first connections of a process and again
//! when the process has made none for some minutes. So the test keeps the PC busy while it
//! connects, and it is the only test in this file, because each file in tests/ runs as a process of
//! its own.
use csd_gpu_miner::stratum::StratumClient;
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc};
use std::time::{Duration, Instant};

/// Let one miner in, the way the pool does.
fn let_in(sock: &mut TcpStream) {
    let mut lines = BufReader::new(sock.try_clone().unwrap()).lines();
    for _ in 0..2 {
        let ask: Value = serde_json::from_str(&lines.next().unwrap().unwrap()).unwrap();
        let result = match ask["method"].as_str() {
            Some("mining.subscribe") => json!([[], "aabbccdd", 4]),
            _ => json!(true), // mining.authorize
        };
        let answer = json!({"id": ask["id"], "result": result, "error": null});
        sock.write_all(format!("{answer}\n").as_bytes()).unwrap();
    }
}

/// Keep every processor busy until the returned flag is set.
fn busy() -> Arc<AtomicBool> {
    let enough = Arc::new(AtomicBool::new(false));
    let processors = std::thread::available_parallelism().map_or(4, |n| n.get());
    for _ in 0..processors * 3 {
        let enough = Arc::clone(&enough);
        std::thread::spawn(move || while !enough.load(Ordering::Relaxed) {});
    }
    enough
}

#[test]
fn every_miner_comes_back_after_the_watchdog_cuts_its_first_connection() {
    const MINERS: usize = 4;
    let pool = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = pool.local_addr().unwrap().to_string();
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        let mut held = Vec::new(); // the pool goes silent, but it closes nothing
        for sock in pool.incoming() {
            let mut sock = sock.unwrap();
            let_in(&mut sock);
            held.push(sock);
            let _ = tx.send(());
        }
    });

    let enough = busy();
    let miners: Vec<_> = (0..MINERS)
        .map(|_| StratumClient::connect(&addr, "csd1testworker").unwrap())
        .collect();
    enough.store(true, Ordering::Relaxed);
    for _ in 0..MINERS {
        rx.recv().unwrap();
    }

    for miner in &miners {
        miner.watchdog_handle().request_reconnect();
    }
    // A reader notices the cut within its read limit of 5 s, and then waits 1 s.
    let end = Instant::now() + Duration::from_secs(30);
    let back = (0..MINERS)
        .take_while(|_| {
            rx.recv_timeout(end.saturating_duration_since(Instant::now()))
                .is_ok()
        })
        .count();
    std::mem::forget(miners); // to end them properly takes up to 5 s each
    assert_eq!(back, MINERS, "miners that connected again after the cut");
}
