// Fixture for the async task view (tests/debug-async_spec.lua): every task below is parked at a known
// `.await` when the program reaches `breakpoint_here` or the `spin` loop. Lines are found by their tags.
use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use futures::stream::{FuturesUnordered, StreamExt};
use tokio::sync::{mpsc, oneshot, Mutex};

const LONG: Duration = Duration::from_secs(600);

async fn leaf(ms: u64) {
    tokio::time::sleep(Duration::from_millis(ms)).await; // AWAIT_LEAF
}

async fn middle(id: u32) -> u32 {
    let label = format!("task {id}");
    leaf(600_000).await; // AWAIT_MIDDLE
    label.len() as u32
}

async fn consumer(mut rx: mpsc::Receiver<u32>) {
    while let Some(v) = rx.recv().await {
        // AWAIT_RECV
        println!("got {v}");
    }
}

async fn locker(shared: Arc<Mutex<u32>>) {
    let mut guard = shared.lock().await; // AWAIT_LOCK
    *guard += 1;
}

struct Service {
    name: &'static str,
}

impl Service {
    async fn serve(&self) {
        let inner = async {
            leaf(700_000).await; // AWAIT_IN_BLOCK
        };
        inner.await; // AWAIT_BLOCK
        println!("{}", self.name);
    }
}

async fn waits_on_task(handle: tokio::task::JoinHandle<u32>) {
    let n = handle.await; // AWAIT_JOIN_HANDLE
    println!("{n:?}");
}

async fn selecting(rx: oneshot::Receiver<u32>) {
    tokio::select! { // AWAIT_SELECT
        _ = leaf(800_000) => {}
        v = rx => println!("{v:?}"),
    }
}

async fn joining() {
    tokio::join!(leaf(900_000), middle(9)); // AWAIT_JOIN
}

fn boxed(n: u64) -> Pin<Box<dyn Future<Output = ()> + Send>> {
    Box::pin(async move {
        leaf(n).await; // AWAIT_IN_BOXED
    })
}

async fn dynamic() {
    boxed(910_000).await; // AWAIT_DYN
}

async fn unordered() {
    let mut set = FuturesUnordered::new();
    for n in [920_000u64, 930_000] {
        set.push(leaf(n));
    }
    while set.next().await.is_some() {} // AWAIT_UNORDERED
}

async fn timed() {
    let _ = tokio::time::timeout(LONG, middle(7)).await; // AWAIT_TIMEOUT
}

/// Never yields: the task is running (not suspended) whenever the debugger looks.
async fn busy(stop: Arc<AtomicBool>) {
    spin(&stop); // RUNNING_CALL
}

#[inline(never)]
fn spin(stop: &AtomicBool) {
    while !stop.load(Ordering::SeqCst) {
        std::hint::spin_loop(); // SPIN
    }
}

#[inline(never)]
fn breakpoint_here() {
    println!("STOP"); // STOP
}

async fn scenario(spin_forever: bool) {
    let shared = Arc::new(Mutex::new(0u32));
    let held = shared.clone().lock_owned().await;
    let (tx, rx) = mpsc::channel::<u32>(4);
    let (one_tx, one_rx) = oneshot::channel::<u32>();
    let stop = Arc::new(AtomicBool::new(false));

    let target = tokio::spawn(middle(1));
    let mut tasks = vec![
        tokio::spawn(consumer(rx)),
        tokio::spawn(locker(shared.clone())),
        tokio::spawn(async move {
            Service { name: "svc" }.serve().await; // AWAIT_SERVE
        }),
        tokio::spawn(waits_on_task(target)),
        tokio::spawn(selecting(one_rx)),
        tokio::spawn(joining()),
        tokio::spawn(dynamic()),
        tokio::spawn(unordered()),
        tokio::spawn(timed()),
    ];

    let local = tokio::task::LocalSet::new();
    local.spawn_local(async {
        leaf(940_000).await; // AWAIT_LOCAL
    });
    local
        .run_until(async {
            // only a multi-threaded runtime has a second thread to run it while this one waits
            if spin_forever {
                tasks.push(tokio::spawn(busy(stop.clone())));
            }
            tokio::time::sleep(Duration::from_millis(300)).await;
            breakpoint_here(); // MAIN_CALL
            tokio::time::sleep(LONG).await; // AWAIT_MAIN
        })
        .await; // AWAIT_RUN_UNTIL

    drop((held, tx, one_tx, tasks));
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let current = args.iter().any(|a| a == "current");
    let spin = args.iter().any(|a| a == "spin");
    let mut builder = if current {
        tokio::runtime::Builder::new_current_thread()
    } else {
        tokio::runtime::Builder::new_multi_thread()
    };
    let runtime = builder
        .worker_threads(3)
        .enable_all()
        .build()
        .expect("runtime");
    runtime.block_on(scenario(spin));
}
