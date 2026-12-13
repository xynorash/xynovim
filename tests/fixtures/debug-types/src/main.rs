// Every place the debugger names a type, for tests/debug-types_spec.lua: scalars, pointers, references,
// containers, enums, shadowing, generics. Lines marked STOP / GENERIC are breakpoints.
use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::rc::Rc;
use std::sync::Arc;

#[allow(dead_code)]
struct P {
    a: u8,
    g: i8,
    f: usize,
    l: isize,
    p: char,
}

#[allow(dead_code)]
enum E {
    A,
    B(u16),
    C { x: *const u8, y: *mut i64 },
}

#[allow(dead_code)]
struct W<'a> {
    r: &'a u16,
    rm: &'a mut u32,
    s: &'a str,
    arr: [u8; 4],
    f: fn(u32) -> u64,
    b: Box<u16>,
    raw: *const P,
    nest: Vec<Vec<i8>>,
}

fn generic<T: Copy>(value: T) -> T {
    let copy: T = value;
    std::hint::black_box(&copy); // GENERIC
    copy
}

fn run(x: &u16, rm: &mut u32, n: usize) {
    let p = P { a: 1, g: -1, f: 6, l: -6, p: 'é' };
    let port: u16 = 8080;
    let v: Vec<u16> = vec![1, 2, 3];
    let w = W {
        r: x,
        rm,
        s: "hi",
        arr: [1, 2, 3, 4],
        f: |a| a as u64,
        b: Box::new(9),
        raw: &p,
        nest: vec![vec![-1]],
    };
    let e = E::B(3);
    let e2 = E::C { x: &p.a, y: std::ptr::null_mut() };
    let mut m: HashMap<usize, i8> = HashMap::new();
    m.insert(1, -2);
    let mut set: HashSet<u64> = HashSet::new();
    set.insert(5);
    let mut tree: BTreeMap<u32, isize> = BTreeMap::new();
    tree.insert(1, 2);
    let mut dq: VecDeque<i16> = VecDeque::new();
    dq.push_back(-3);
    let o: Option<u64> = Some(4);
    let res: Result<usize, i16> = Err(-1);
    let rc: Rc<u32> = Rc::new(1);
    let arc: Arc<Vec<usize>> = Arc::new(vec![1]);
    let ptr: *const u16 = x;
    let pp: &&u16 = &x;
    let pair: (u8, i128) = (1, -1);
    let big = [1u16; 3];
    let shadow = 1u8;
    {
        let shadow = 2u64;
        std::hint::black_box((&p.g, &p.f, &p.l, &p.p, &w.r, &w.rm, &w.s, &w.arr, &w.f, &w.b, &w.raw)); // STOP
        std::hint::black_box((&shadow, &port, &v, &w.nest, &e, &e2, &m, &set, &tree, &dq, &o, &res, &rc, &arc));
    }
    std::hint::black_box((&shadow, &ptr, &pp, &pair, &big, n));
}

fn main() {
    let x = 5u16;
    let mut y = 6u32;
    run(&x, &mut y, 3);
    generic(7usize);
    generic(-1i8);
}
