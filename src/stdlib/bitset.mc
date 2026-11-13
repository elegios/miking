include "int.mc"
include "seq.mc"
include "parray.mc"

let _intWidth = 30

type BitSet = PA Int

let _bsWord : BitSet -> Int -> Int = lam bs. lam i.
  if lti i (lengthPA bs) then getPA bs i else 0

let _bsMask : Int -> Int = lam n. slli 1 (modi n _intWidth)

-- The empty bitset
let bsEmpty : BitSet = emptyPA

-- Check if an element is in the bitset
let bsMem : Int -> BitSet -> Bool = lam n. lam bs.
  if lti n 0 then false
  else neqi (andi (_bsWord bs (divi n _intWidth)) (_bsMask n)) 0

recursive let _bsGrow : PA Int -> Int -> PA Int = lam elems. lam len.
  if lti (lengthPA elems) len then _bsGrow (addPA elems 0) len else elems
end

-- Add an element to the bitset
let bsInsert : Int -> BitSet -> BitSet = lam n. lam bs.
  if lti n 0 then error "bsInsert: negative element" else
  let i = divi n _intWidth in
  let old = _bsWord bs i in
  let new = ori old (_bsMask n) in
  if eqi old new then bs else
  setPA (_bsGrow bs (addi i 1)) i new

-- Remove an element from the bitset
let bsRemove : Int -> BitSet -> BitSet = lam n. lam bs.
  if lti n 0 then bs else
  let i = divi n _intWidth in
  let old = _bsWord bs i in
  let new = andi old (noti (_bsMask n)) in
  if eqi old new then bs else
  setPA bs i new

recursive let _bsPopcount : Int -> Int = lam w.
  if eqi w 0 then 0 else addi 1 (_bsPopcount (andi w (subi w 1)))
end

let _bsZipWith : (Int -> Int -> Int) -> Int -> BitSet -> BitSet -> BitSet
  = lam f. lam len. lam a. lam b.
    recursive let work = lam acc. lam i.
      if eqi i len then acc else
      work (addPA acc (f (_bsWord a i) (_bsWord b i))) (addi i 1)
    in work emptyPA 0

-- The union of two bitsets
let bsUnion : BitSet -> BitSet -> BitSet = lam a. lam b.
  _bsZipWith ori (maxi (lengthPA a) (lengthPA b)) a b

-- The intersection of two bitsets
let bsIntersection : BitSet -> BitSet -> BitSet = lam a. lam b.
  _bsZipWith andi (mini (lengthPA a) (lengthPA b)) a b

-- The elements of the first bitset that are not in the second
let bsDifference : BitSet -> BitSet -> BitSet = lam a. lam b.
  _bsZipWith (lam x. lam y. andi x (noti y)) (lengthPA a) a b

-- The number of elements in a bitset
let bsSize : BitSet -> Int = lam bs.
  let len = lengthPA bs in
  recursive let work = lam acc. lam i.
    if eqi i len then acc else
    work (addi acc (_bsPopcount (getPA bs i))) (addi i 1)
  in work 0 0

-- Check if a bitset is empty
let bsIsEmpty : BitSet -> Bool = lam bs.
  let len = lengthPA bs in
  recursive let work = lam i.
    if eqi i len then true else
    if neqi (getPA bs i) 0 then false else work (addi i 1)
  in work 0

-- An arbitrary ordering on bitsets
let bsCmp : BitSet -> BitSet -> Int = lam a. lam b.
  let len = maxi (lengthPA a) (lengthPA b) in
  recursive let work = lam i.
    if eqi i len then 0 else
    let c = subi (_bsWord a i) (_bsWord b i) in
    if neqi c 0 then c else work (addi i 1)
  in work 0

mexpr

let fromSeq = foldl (lam bs. lam n. bsInsert n bs) bsEmpty in

utest bsIsEmpty bsEmpty with true in
utest bsSize bsEmpty with 0 in
utest bsMem 0 bsEmpty with false in
utest bsMem (negi 1) bsEmpty with false in

let s = fromSeq [0, 1, 29, 30, 31, 59, 60, 1000] in
utest bsSize s with 8 in
utest bsIsEmpty s with false in
utest map (lam n. bsMem n s) [0, 1, 2, 28, 29, 30, 31, 32, 59, 60, 61, 999, 1000, 1001]
with [true, true, false, false, true, true, true, false, true, true, false, false, true, false] in

utest bsSize (bsInsert 29 s) with 8 in
utest bsSize (bsRemove 2 s) with 8 in
let s2 = bsRemove 29 (bsRemove 1000 s) in
utest bsSize s2 with 6 in
utest bsMem 29 s2 with false in
utest bsMem 1000 s2 with false in
utest bsMem 30 s2 with true in
utest bsMem 1000 (bsInsert 1000 s2) with true in

utest bsIsEmpty (bsRemove 5 (bsInsert 5 bsEmpty)) with true in

utest bsCmp s s with 0 in
utest bsCmp (fromSeq [3, 1, 2]) (fromSeq [1, 2, 3]) with 0 in
utest bsCmp (bsRemove 1000 (bsInsert 1000 bsEmpty)) bsEmpty with 0 in
utest bsCmp (bsRemove 1000 (bsInsert 1000 (fromSeq [7]))) (fromSeq [7]) with 0 in
utest neqi (bsCmp (fromSeq [1]) (fromSeq [2])) 0 with true in
utest neqi (bsCmp (fromSeq [1, 100]) (fromSeq [1, 101])) 0 with true in
let a = fromSeq [1, 40] in
let b = fromSeq [2, 40] in
utest gti (bsCmp a b) 0 with lti (bsCmp b a) 0 in
utest neqi (bsCmp s s2) 0 with true in

let toSeq = lam bs. filter (lam n. bsMem n bs) (range 0 100 1) in
let a = fromSeq [0, 3, 29, 30, 45, 61] in
let b = fromSeq [3, 30, 31, 90] in

let u = bsUnion a b in
utest toSeq u with [0, 3, 29, 30, 31, 45, 61, 90] in
utest bsSize u with 8 in
utest bsCmp u (bsUnion b a) with 0 in
utest bsCmp (bsUnion a bsEmpty) a with 0 in
utest bsCmp (bsUnion bsEmpty a) a with 0 in

let i = bsIntersection a b in
utest toSeq i with [3, 30] in
utest bsSize i with 2 in
utest bsCmp i (bsIntersection b a) with 0 in
utest bsIsEmpty (bsIntersection a bsEmpty) with true in
utest bsIsEmpty (bsIntersection (fromSeq [1]) (fromSeq [95])) with true in

let d = bsDifference a b in
utest toSeq d with [0, 29, 45, 61] in
utest bsSize d with 4 in
utest toSeq (bsDifference b a) with [31, 90] in
utest bsSize (bsDifference b a) with 2 in
utest bsCmp (bsDifference a bsEmpty) a with 0 in
utest bsIsEmpty (bsDifference a a) with true in
utest bsCmp (bsDifference (fromSeq [1, 95]) (fromSeq [95])) (fromSeq [1]) with 0 in

()
