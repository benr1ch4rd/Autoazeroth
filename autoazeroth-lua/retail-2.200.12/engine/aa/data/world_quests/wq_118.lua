-- aa/data/world_quests/wq_118.lua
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
  mapId = 118,
  q = {
    [59772]={i=0,o={{t=0,id=172476,n=5,s="tdb"}},c={7555,2625,533,25}},
    [59782]={i=0,o={{t=0,id=168079,n=6,s="tdb"},{t=0,id=168078,n=6,s="tdb"}},c={8509,1300,628,25}},
    [59783]={i=0,o={{t=1,id=181497,n=1,s="tdb"},{t=0,id=168077,n=8,s="tdb"}},c={8509,1300,628,25}},
    [59838]={i=0,o={{t=0,id=174966,n=5,s="tdb"},{t=0,id=169221,n=5,s="tdb"}},c={7555,2625,533,25}},
    [59847]={i=0,o={{t=0,id=173231,n=34,s="wh"},{t=0,id=173285,n=17,s="wh"},{t=0,id=173233,n=15,s="wh"},{t=0,id=169296,n=20,s="wh"},{t=0,id=173278,n=20,s="wh"},{t=0,id=174375,n=15,s="wh"},{t=0,id=165896,n=10,s="wh"}},c={7560,2624,533,25}},
    [59851]={i=0,o={{t=0,id=173079,n=12,s="tdb"}},c={7555,2625,533,25}},
    [59863]={i=0,o={{t=0,id=173124,n=5,s="wh"}},c={7939,856,461,25}},
    [59878]={i=0,o={{t=0,id=168026,n=4,s="tdb"},{t=0,id=168024,n=12,s="tdb"}},c={8508,988,548,25}},
    [60841]={i=0,o={{t=0,id=166181,n=6,s="tdb"},{t=0,id=172866,n=6,s="tdb"}},c={8508,988,548,25}},
    [62262]={i=0,o={{t=1,id=183139,n=20,s="tdb"}},c={8547,952,547,25}},
    [62295]={i=0,o={{t=0,id=168477,n=20,s="wh"},{t=0,id=168520,n=34,s="wh"},{t=0,id=168516,n=34,s="wh"},{t=0,id=168465,n=50,s="wh"},{t=0,id=174019,n=25,s="wh"}},c={8180,2755,0,25}},
    [62365]={i=0,o={{t=0,id=174103,n=1,s="tdb"},{t=1,id=183442,n=8,s="tdb"},{t=0,id=174121,n=3,s="tdb"}},c={6654,3225,810,25}},
    [62473]={i=0,o={{t=1,id=183757,n=8,s="tdb"},{t=1,id=183758,n=8,s="tdb"}},c={8561,924,548,25}},
    [62553]={i=0,o={{t=0,id=174536,n=1,s="tdb"},{t=0,id=174483,n=1,s="tdb"},{t=0,id=174535,n=1,s="tdb"},{t=0,id=168227,n=12,s="tdb"}},c={8508,988,548,25}},
    [62584]={i=0,o={{t=1,id=183832,n=6,s="tdb"},{t=0,id=174586,n=3,s="tdb"}},c={7555,2625,533,25}},
  },
}
