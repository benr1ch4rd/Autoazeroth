-- aa/data/world_quests/wq_1543.lua
-- GENERATED from client build 68887 + TrinityCore TDB + Wowhead.
-- do not hand-edit -- regenerate with: python tools/wq_pack.py
--
-- Schema:  q[questId] = { i = questInfoId,
--                         o = { { t=type, id=objectId, n=amount,
--                                 s=source, c={x,y,z,radius} }, ... },
--                         c = { x, y, z, radius } }   -- quest-level fallback
--
-- Objective types: 0 Monster  1 Item  2 GameObject  3 TalkTo  19 AreaTriggerEnter
-- Sources: wh = Wowhead, tdb = TrinityCore
--
-- NO NAMES BY DESIGN. Names carry non-ASCII and check_ascii.py is a deploy
-- gate; the IDs are what the engine matches on. Do not add a name field.
--
-- This module returns a data table directly. It does not need an engine
-- handle or any other vararg.
return {
  build = 68887,
  mapId = 1543,
  q = {
    [59183]={i=0,o={{t=0,id=158314,n=1,s="tdb"}},c={5413,7476,0,25}},
    [59229]={i=0,o={{t=0,id=161172,n=1,s="tdb"}},c={5222,7248,0,25}},
    [59259]={i=0,o={{t=0,id=154330,n=1,s="tdb"}},c={4361,6993,0,25}},
    [60622]={i=0,o={{t=1,id=180035,n=1,s="tdb"}},c={4582,6723,4846,25}},
    [60646]={i=0,o={{t=1,id=184614,n=10,s="tdb"},{t=0,id=176180,n=1,s="tdb"},{t=0,id=176181,n=1,s="tdb"}},c={4582,6723,4846,25}},
    [60762]={i=0,o={{t=0,id=170169,n=10,s="tdb"}},c={4582,6725,4846,25}},
    [60775]={i=0,o={{t=0,id=170259,n=5,s="tdb"}},c={4582,6725,4846,25}},
    [61062]={i=0,o={{t=0,id=157964,n=1,s="tdb"}},c={4361,6993,0,25}},
    [61075]={i=0,o={{t=0,id=171179,n=4,s="tdb"}},c={4582,6723,4846,25}},
    [61079]={i=0,o={{t=0,id=171208,n=4,s="tdb"}},c={4582,6723,4846,25}},
    [61088]={i=0,o={{t=0,id=171249,n=8,s="tdb"}},c={4582,6723,4846,25}},
    [61103]={i=0,o={{t=0,id=167322,n=4,s="tdb"},{t=0,id=167323,n=6,s="tdb"}},c={4582,6725,4846,25}},
    [61104]={i=0,o={{t=2,id=354937,n=3,s="tdb"},{t=0,id=171307,n=1,s="tdb"}},c={4582,6723,4846,25}},
    [62214]={i=1,o={{t=0,id=170628,n=5,s="tdb"},{t=0,id=175707,n=3,s="tdb"},{t=0,id=175700,n=1,s="tdb"}},c={4582,6724,4846,25}},
    [62239]={i=0,o={{t=0,id=173833,n=8,s="tdb"}},c={3739,6171,0,25}},
    [63031]={i=0,o={{t=1,id=184510,n=10,s="tdb"}},c={4792,7791,4841,25}},
    [63038]={i=1,o={{t=0,id=175798,n=8,s="tdb"}},c={4123,7395,4814,25}},
    [63039]={i=0,o={{t=1,id=184511,n=8,s="tdb"}},c={4410,7749,4915,25}},
    [63040]={i=1,o={{t=0,id=175793,n=5,s="tdb"},{t=0,id=175795,n=3,s="tdb"}},c={4123,7395,4814,25}},
    [63043]={i=0,o={{t=2,id=364916,n=10,s="tdb"}},c={5328,7503,4786,25}},
    [63047]={i=0,o={{t=1,id=184552,n=9,s="tdb"}},c={5064,7610,4738,25}},
    [63050]={i=0,o={{t=1,id=184556,n=12,s="tdb"}},c={4632,7057,4825,25}},
    [63062]={i=0,o={{t=0,id=175973,n=1,s="tdb"},{t=0,id=176377,n=100,s="tdb"}},c={4437,7508,4829,25}},
    [63069]={i=0,o={{t=1,id=184579,n=18,s="tdb"}},c={4014,6744,4805,25}},
    [63072]={i=0,o={{t=1,id=184585,n=15,s="tdb"}},c={3452,6713,4735,25}},
    [63100]={i=0,o={{t=0,id=176027,n=10,s="tdb"}},c={4481,7632,4864,25}},
    [63166]={i=0,o={{t=0,id=176025,n=6,s="tdb"}},c={5156,7436,4783,25}},
    [63179]={i=0,o={{t=0,id=176140,n=8,s="tdb"}},c={5083,7057,4761,25}},
    [64531]={i=112,o={{t=0,id=178958,n=1,s="tdb"}},c={4528,5817,0,25}},
    [64554]={i=268,o={{t=0,id=178164,n=1,s="tdb"},{t=0,id=177926,n=1,s="tdb"},{t=0,id=177524,n=4,s="tdb"},{t=0,id=178242,n=1,s="tdb"},{t=0,id=178243,n=1,s="tdb"},{t=0,id=178244,n=4,s="tdb"},{t=0,id=178245,n=1,s="tdb"},{t=0,id=178246,n=1,s="tdb"},{t=0,id=178247,n=1,s="tdb"},{t=0,id=178248,n=1,s="tdb"},{t=0,id=178249,n=1,s="tdb"},{t=0,id=180519,n=1,s="tdb"}},c={5263,7429,4828,25}},
    [66618]={i=111,o={{t=0,id=178958,n=1,s="tdb"}},c={4528,5817,0,25}},
  },
}
