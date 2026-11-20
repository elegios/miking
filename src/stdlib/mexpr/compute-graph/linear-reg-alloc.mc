-- This file provides a simple "register" allocator that assumes
-- straight line code, has a nice single pass interface, and yet tries
-- to reuse registers whose contents have died.
--
-- Intended usage:
-- * Use `linRegAllocMk` to create an allocator. Treat it as a linear
--   value.
-- * For each instruction, use `linRegAllocAssignments` to know where
--   to read, then `linRegAllocUpdate` with the values you needed to
--   read and anything you just defined.
-- * Call `linRegAllocDone` when all instructions are processed.
--
-- Note that `linRegAllocAssignments` and `linRegAllocMaxUsed` return
-- `Lazy _` values. These must not be forced until `linRegAllocDone`
-- is called, this is what enables a "single pass" interface.

include "basic-types.mc"
include "bool.mc"
include "char.mc"
include "seq.mc"
include "map.mc"
include "set.mc"
include "option.mc"
include "lazy.mc"
include "thunk.mc"

type LinearRegAlloc x =
  { forwardState : Lazy
    { assignments : Map x Int
    , usedInternal : Set Int
    , freeInternal : Set Int
    , nextFree : Int
    }
  , futureLive : Thunk (Set x)
  , cmp : x -> x -> Int
  }

let linRegAllocMk : all x. (x -> x -> Int) -> LinearRegAlloc x = lam cmp.
  { forwardState = lazyPure
    { assignments = mapEmpty cmp
    , usedInternal = setEmpty subi
    , freeInternal = setEmpty subi
    , nextFree = 0
    }
  , futureLive = mkThunk (lazy (lam. "LinearRegAlloc initial futureLive"))
  , cmp = cmp
  }

let linRegAllocMaxUsed : all x. LinearRegAlloc x -> Lazy (Option Int)
  = lam lra. lazy (lam.
    let nextFree = (lazyForce lra.forwardState).nextFree in
    if eqi nextFree 0 then None () else Some (subi nextFree 1))

let linRegAllocAssignments : all x. LinearRegAlloc x -> Lazy (Map x Int)
  = lam lra. lazy (lam. (lazyForce lra.forwardState).assignments)

-- Do compaction, moving `nextFree` down if possible (and filtering
-- `freeInternal` as appropriate)
let _linRegAllocCompact
  : all x. {assignments : Map x Int, usedInternal : Set Int, freeInternal : Set Int, nextFree : Int}
  -> {assignments : Map x Int, usedInternal : Set Int, freeInternal : Set Int, nextFree : Int}
  = lam st.
    let maxIdx = optionMapOr -1 (lam x. x.0) (mapGetMax st.usedInternal) in
    if eqi (addi maxIdx 1) st.nextFree then st else
    { st with freeInternal = setFilter (lam x. lti x maxIdx) st.freeInternal
    , nextFree = addi maxIdx 1
    }

let linRegAllocUpdate
  : all x. {used : Set x, defined : [x]}
  -> LinearRegAlloc x
  -> LinearRegAlloc x
  = lam x. lam lra.
    let pastLive = lra.futureLive in
    let futureLive = mkThunk (lazy (lam. "LinearRegAlloc futureLive")) in

    pastLive.lazy (lam.
      pastLive.blackhole ();
      let live = setUnion (futureLive.read ()) x.used in
      let live = foldl (lam live. lam def. setRemove def live) live x.defined in
      pastLive.write live
    );

    let pastState = lra.forwardState in
    let futureState = lazy (lam.
      let st = lazyForce pastState in
      let futureLive = futureLive.read () in

      -- Remove things that aren't used beyond this point, putting
      -- them in `freeInternal`
      let lastUse = setSubtract x.used futureLive in
      let removeUse = lam st. lam vref.
        match mapLookup vref st.assignments with Some idx then
          { st with assignments = mapRemove vref st.assignments
          , usedInternal = setRemove idx st.usedInternal
          , freeInternal = setInsert idx st.freeInternal
          }
        else st in
      let st = setFold removeUse st lastUse in

      -- Add any newly defined things, but only if they're actually
      -- used beyond this point
      let addDef = lam st. lam def.
        if setMem def futureLive then
          match mapRemoveMin st.freeInternal with Some (idx, _, freeInternal) then
            { st with freeInternal = freeInternal
            , assignments = mapInsert def idx st.assignments
            , usedInternal = setInsert idx st.usedInternal
            }
          else
            { st with nextFree = addi st.nextFree 1
            , assignments = mapInsert def st.nextFree st.assignments
            , usedInternal = setInsert st.nextFree st.usedInternal
            }
        else st in
      let st = foldl addDef st x.defined in

      _linRegAllocCompact st
    ) in

    {lra with futureLive = futureLive, forwardState = futureState}

-- This models split control-flow, where all splits keep flowing from
-- the original, but they'll never rejoin. Each split must get a call
-- to `linRegAllocDone`.
let linRegAllocSplit : all x. Int -> LinearRegAlloc x -> [LinearRegAlloc x]
  = lam n. lam lra.
    let pastLive = lra.futureLive in
    let futureLives = create n
      (lam. mkThunk (lazy (lam. "LinearRegAlloc split futureLive"))) in

    pastLive.lazy (lam.
      pastLive.blackhole ();
      pastLive.write
        (foldl (lam acc. lam t. setUnion acc (t.read ())) (setEmpty lra.cmp) futureLives)
    );

    let pastState = lra.forwardState in
    let mkSplit = lam futureLive.
      let futureState = lazy (lam.
        let st = lazyForce pastState in
        let futureLive = futureLive.read () in
        let dropDead = lam st. lam x. lam idx.
          if setMem x futureLive then st else
          { st with assignments = mapRemove x st.assignments
          , usedInternal = setRemove idx st.usedInternal
          , freeInternal = setInsert idx st.freeInternal
          } in
        _linRegAllocCompact (mapFoldWithKey dropDead st st.assignments)
      ) in
      {lra with futureLive = futureLive, forwardState = futureState} in
    map mkSplit futureLives

let linRegAllocDone : all x. LinearRegAlloc x -> () = lam lra. lra.futureLive.write (setEmpty lra.cmp)

mexpr

-- One entry per call to `linRegAllocMk`, `linRegAllocUpdate`, and
-- `linRegAllocDone`, in that order
let run : [(Set Char, [Char])] -> [(Map Char Int, Option Int)] = lam instrs.
  let observe = lam lra.
    (linRegAllocAssignments lra, linRegAllocMaxUsed lra) in
  let lra = linRegAllocMk cmpChar in
  let first = observe lra in
  let step = lam lra. lam instr.
    match instr with (used, defined) in
    let lra = linRegAllocUpdate {used = used, defined = defined} lra in
    (lra, observe lra) in
  match mapAccumL step lra instrs with (lra, steps) in
  linRegAllocDone lra;
  let last = observe lra in
  map
    (lam o. (lazyForce o.0, lazyForce o.1))
    (join [[first], steps, [last]]) in

let eqRun = eqSeq (lam l. lam r.
  and
    (eqSeq (lam a. lam b. and (eqc a.0 b.0) (eqi a.1 b.1)) (mapBindings l.0) r.0)
    (optionEq eqi l.1 r.1)) in

let s = setOfSeq cmpChar in

-- a = ...
-- b = f a
-- c = f a b  (last use of a and b)
-- e = f c    (e is never used)
-- d = f c
-- f c d      (last use of c and d)
utest run
  [ (s "", "a")
  , (s "a", "b")
  , (s "ab", "c")
  , (s "c", "e")
  , (s "c", "d")
  , (s "cd", "")
  ]
with
  [ ([], None ())
  , ([('a', 0)], Some 0)
  , ([('a', 0), ('b', 1)], Some 1)
  -- c reuses a's register, and b's register is compacted away
  , ([('c', 0)], Some 0)
  -- e is dead, so it gets no register
  , ([('c', 0)], Some 0)
  , ([('c', 0), ('d', 1)], Some 1)
  , ([], None ())
  , ([], None ())
  ]
using eqRun in

-- A freed register below the highest used one is reused
-- a = ...
-- b = ...
-- f a        (last use of a)
-- c = ...
-- f b c
utest run
  [ (s "", "a")
  , (s "", "b")
  , (s "a", "")
  , (s "", "c")
  , (s "bc", "")
  ]
with
  [ ([], None ())
  , ([('a', 0)], Some 0)
  , ([('a', 0), ('b', 1)], Some 1)
  , ([('b', 1)], Some 1)
  , ([('b', 1), ('c', 0)], Some 1)
  , ([], None ())
  , ([], None ())
  ]
using eqRun in

-- Multiple definitions in one instruction
-- (a, b, e) = ...  (e is never used)
-- f a              (last use of a)
-- c = ...
-- f b c
utest run
  [ (s "", "abe")
  , (s "a", "")
  , (s "", "c")
  , (s "bc", "")
  ]
with
  [ ([], None ())
  , ([('a', 0), ('b', 1)], Some 1)
  , ([('b', 1)], Some 1)
  , ([('b', 1), ('c', 0)], Some 1)
  , ([], None ())
  , ([], None ())
  ]
using eqRun in

-- Splitting drops what is dead in each split, without moving anything
-- else
-- a = ...
-- b = ...
-- split:
-- 1. f a       (b is dead in this split, its slot is compacted away)
-- 2. c = ...   (a is dead in this split, c reuses its slot)
--    f b c
let runSplit = lam.
  let observe = lam lra.
    (linRegAllocAssignments lra, linRegAllocMaxUsed lra) in
  let lra = linRegAllocMk cmpChar in
  let lra = linRegAllocUpdate {used = s "", defined = "a"} lra in
  let lra = linRegAllocUpdate {used = s "", defined = "b"} lra in
  let beforeSplit = observe lra in
  match linRegAllocSplit 2 lra with [l, r] in
  let lStart = observe l in
  let l = linRegAllocUpdate {used = s "a", defined = ""} l in
  let lEnd = observe l in
  linRegAllocDone l;
  let rStart = observe r in
  let r = linRegAllocUpdate {used = s "", defined = "c"} r in
  let rMid = observe r in
  let r = linRegAllocUpdate {used = s "bc", defined = ""} r in
  linRegAllocDone r;
  map
    (lam o. (lazyForce o.0, lazyForce o.1))
    [beforeSplit, lStart, lEnd, rStart, rMid] in

utest runSplit ()
with
  [ ([('a', 0), ('b', 1)], Some 1)
  , ([('a', 0)], Some 0)
  , ([], None ())
  , ([('b', 1)], Some 1)
  , ([('b', 1), ('c', 0)], Some 1)
  ]
using eqRun in

()
