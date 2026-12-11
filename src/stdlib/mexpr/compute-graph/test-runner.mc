-- Runs a single file through the loader, `./peval.mc` (without
-- inlining, so functions become blocks), and `compileGraph` from
-- `./compile.mc`, then prints the generated code, first as a deep
-- embedding (see `ssaDeepEmbedding`), then in full. The file can use
-- four extra constants, all of type `all s. all r. GraphEvent s r ->
-- r` (see `./runtime.mc`), which become `IEvent`s:
-- * `event`: with `update`, without `delete`.
-- * `eventD`: with `update` and `delete`.
-- * `eventC`: without `update` or `delete`.
-- * `eventCD`: without `update`, with `delete`.
--
-- Usage: <runner> <file>

include "basic-types.mc"
include "common.mc"
include "option.mc"
include "bool.mc"
include "seq.mc"
include "string.mc"
include "map.mc"
include "set.mc"
include "name.mc"
include "list.mc"
include "lazy.mc"
include "thunk.mc"
include "mexpr/info.mc"
include "mexpr/ast.mc"
include "mexpr/ast-builder.mc"
include "mexpr/pprint.mc"
include "mexpr/type-check.mc"
include "mexpr/const-transformer.mc"
include "mexpr/instantiated-vars.mc"
include "mexpr/generate-utest.mc"
include "mexpr/deadcode.mc"
include "mexpr/side-effect.mc"
include "mexpr/const-arity.mc"
include "mlang/loader.mc"
include "./peval.mc"
include "./compile.mc"

lang GraphEventConst =
  PEvalGraphConst + GraphEventInstruction + AppTypeAst + ConTypeAst +
  ConstSideEffectBase + ConstArity
  syn Const += | CGraphEvent {hasUpdate : Bool, hasDelete : Bool, tyConGraphEvent : Name}

  sem tyConstBase d += | CGraphEvent x ->
    tyall_ "s" (tyall_ "r"
      (tyarrow_
        (tyapp_ (tyapp_ (ntycon_ x.tyConGraphEvent) (tyvar_ "s")) (tyvar_ "r"))
        (tyvar_ "r")))

  sem mkDeltaF += | CGraphEvent x -> VConstF (lam env. lam st. lam ty. lam args.
    match args with [event] then
      let localStateTy =
        match unwrapType (pegValTy event) with TyApp {lhs = lhs} then
          match unwrapType lhs with TyApp {rhs = stateTy} then stateTy else tyunknown_
        else tyunknown_ in
      pegEmit ty st (IEvent
        { localStateTy = localStateTy
        , returnTy = ty
        , event = event
        , hasUpdate = x.hasUpdate
        , hasDelete = x.hasDelete
        })
    else error "Wrong number of arguments to an event constant")

  sem getConstStringCode indent += | CGraphEvent x ->
    join ["event", if x.hasUpdate then "" else "C", if x.hasDelete then "D" else ""]

  sem constHasSideEffect += | CGraphEvent _ -> true

  sem constArity += | CGraphEvent _ -> 1
end

lang ComputeGraphTestRunner =
  PEvalGraphDecl + PEvalGraphLam + PEvalGraphLet + PEvalGraphRecLets +
  PEvalGraphType + PEvalGraphVar + PEvalGraphInstantiatedVar + PEvalGraphApp +
  PEvalGraphConst +
  PEvalGraphExt +
  PEvalGraphMatch + PEvalGraphInt + PEvalGraphIntPat +
  PEvalGraphChar + PEvalGraphCharPat + PEvalGraphFloat + PEvalGraphBool +
  PEvalGraphBoolPat + PEvalGraphData + PEvalGraphDataPat +
  PEvalGraphRecord + PEvalGraphRecordPat + PEvalGraphSeq + PEvalGraphArith +
  PEvalGraphIO + PEvalGraphSymb + PEvalGraphShiftInt + PEvalGraphBitwiseInt + PEvalGraphArithFloat +
  PEvalGraphFloatIntConversion + PEvalGraphIntCharConversion +
  PEvalGraphFloatStringConversion + PEvalGraphCmpInt + PEvalGraphCmpFloat +
  PEvalGraphCmpChar + PEvalGraphCmpSymb + PEvalGraphSeqOp +
  PEvalGraphSeqHigherOrderOp +
  PEvalGraphFileOp + PEvalGraphSys + PEvalGraphTime +
  PEvalGraphRandomNumberGenerator + PEvalGraphConTag + PEvalGraphOpaque +
  PEvalGraphUnsafeCoerce +

  ComputeGraphCompileIConstCall + ComputeGraphCompileIEvent + ComputeGraphCompileIExtCall +
  ComputeGraphCompileIBlockCall + ComputeGraphCompileIMatch + ComputeGraphCompileIOpaque +
  GraphEventConst +

  ComposedMCoreLoader + StripUtestLoader + MExprFindInstantiatedVars + MExprPrettyPrint +
  MExprDeadcodeElimination
end

mexpr

use ComputeGraphTestRunner in

match argv with [_, input] then
  -- === Loading ===
  let loader = mkLoader typcheckEnvDefault [StripUtestHook ()] in
  match includeFileExn "." "stdlib::mexpr/compute-graph/runtime.mc" loader with (rt, loader) in
  let tyConGraphEvent = _getTyConExn "GraphEvent" (_getLangEnvExn "GraphRuntime" rt) in
  let eventConst = lam hasUpdate. lam hasDelete.
    let c = CGraphEvent
      {hasUpdate = hasUpdate, hasDelete = hasDelete, tyConGraphEvent = tyConGraphEvent} in
    (getConstStringCode 0 c, c) in
  let loader = addHook loader (ConstTransformerHook
    { consts = ref (_ctBuiltinEnv
      [eventConst true false, eventConst true true, eventConst false false, eventConst false true])
    }) in
  let loader = (includeFileTypeExn (FMCore {includeMExpr = true}) "." input loader).1 in
  -- The loader turns the final expression of the file into a
  -- `let _ = e in {}`, use `e` as the result instead.
  recursive let useLastExpr = lam tm.
    match tm with TmDecl x then
      match (x.decl, x.inexpr) with (DeclLet d, TmRecord r) then
        if and (mapIsEmpty r.bindings) (null (nameGetStr d.ident)) then d.body else tm
      else TmDecl {x with inexpr = useLastExpr x.inexpr}
    else tm in
  -- Unused definitions (e.g., from `./runtime.mc`) may use things
  -- `./peval.mc` doesn't support, so we remove them first.
  let ast = deadcodeElimination (useLastExpr (buildFullAst loader)) in
  let ast = findInstantiatedVars (mapEmpty nameCmp) ast in

  -- === Partial evaluation ===
  let finalBlocks = mkThunk (lazy (lam. "finalBlocks")) in
  let pegEnv : PEGEnv =
    { values = listEmpty
    , tyValues = mapEmpty nameCmp
    , finalBlocks = finalBlocks
    , inline = lam. false
    } in
  let pegSt : PEGState =
    { computedBlocks = mapEmpty cmpPEGBlockKey
    , requestedBlocks = mapEmpty cmpPEGBlockKey
    , instructions = []
    , nextVRef = 0
    , callStack = []
    } in
  match mkTopEvalF ast pegEnv pegSt with (pegSt, retVal) in
  let pegSt = forceAllBlocks pegSt in
  finalBlocks.write
    (mapFromSeq nameCmp
      (map (lam b. (b.name, b)) (mapValues pegSt.computedBlocks)));

  -- === Compilation ===
  let names : CGCNames =
    { tyConUpdate = _getTyConExn "Update" rt
    , conUpdate = _getConExn "Update" rt
    , conKeep = _getConExn "Keep" rt
    , tyConGraphEvent = tyConGraphEvent
    , tyConGraphStructure = _getTyConExn "GraphStructure" rt
    , tyConGraphStep = _getTyConExn "GraphStep" rt
    , conCreateEvent = _getConExn "GraphCreateEvent" rt
    , conUpdateEvent = _getConExn "GraphUpdateEvent" rt
    , conDeleteEvent = _getConExn "GraphDeleteEvent" rt
    , conDone = _getConExn "GraphDone" rt
    , varWrapGraphStep = nameSym "wrapGraphStep"
    , tyConBackAndForth = _getTyConExn "BackAndForth" rt
    , conBAF = _getConExn "BAF" rt
    , varCallBAF = _getVarExn "callBAF" rt
    , varGraphStructure = nameSym "gs"
    } in

  printLn "=== Partial evaluation ===";
  mapFoldWithKey (lam. lam. lam b. print (pegBlockToString b)) () pegSt.computedBlocks;
  printLn "  top:";
  print (pegInstrsToString "    " 0 pegSt.instructions);
  printLn (concat "    value " (pegValToString retVal));

  let compile = lam deep.
    compileGraph {names = names, bitSetWidth = 63, deepEmbedding = deep, paramCount = 0} pegSt retVal in
  printLn "\n=== Generated code (deep embedding) ===";
  printLn (expr2str (compile true));
  printLn "\n=== Generated code ===";
  printLn (expr2str (compile false))
else ()
