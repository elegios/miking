include "gadt.mc"
include "runtime.mc"

type Dist a
con Bernoulli : all a. WithTyEq a Bool Float -> Dist a
con Beta : all a. (WithTyEq a Float Float, Float) -> Dist a
con Assume : all a. all st. WithTyEq st Float (Dist a) -> GraphEvent st a

mexpr

-- let f = lam a. lam b.
--   -- let x = event (Assume (withTyEq (Beta (withTyEq 1.0, 1.0)))) in
--   addf a b in
-- let x = event (Assume (withTyEq (Beta (withTyEq 1.0, 1.0)))) in
-- f x x

let c = event (Assume (withTyEq (Bernoulli (withTyEq 0.5)))) in
if c then
  event (Assume (withTyEq (Bernoulli (withTyEq 0.5))))
else false
