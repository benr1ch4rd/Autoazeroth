-- aa/data/world_quests/wq_23.lua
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
  mapId = 23,
  q = {
    [60542]={i=112,o={{t=0,id=169035,n=1,s="tdb"}},c={1889,-3205,0,25}},
    [86839]={i=0,o={{t=0,id=253943,n=1,s="wh"},{t=0,id=240240,n=1,s="wh"},{t=0,id=237273,n=1,s="wh"}},c={2260,-5260,80,25}},
    [86840]={i=0,o={{t=0,id=237731,n=20,s="wh"},{t=0,id=237739,n=34,s="wh",c={2270,-5212.5,81,127}}},c={2289.5,-5236.5,83,149.5}},
    [86841]={i=0,o={{t=0,id=246279,n=1,s="wh"},{t=1,id=237518,n=1,s="wh"},{t=1,id=237513,n=1,s="wh"},{t=1,id=237519,n=1,s="wh"},{t=1,id=237574,n=1,s="wh"},{t=1,id=237573,n=1,s="wh"},{t=0,id=253566,n=1,s="wh"},{t=0,id=254057,n=1,s="wh"},{t=0,id=241255,n=1,s="wh"}},c={2265,-5267,81,25}},
    [86842]={i=0,o={{t=0,id=253953,n=1,s="wh",c={2261,-5266,81,25}},{t=0,id=242627,n=1,s="wh"},{t=0,id=240714,n=1,s="wh"},{t=0,id=248044,n=1,s="wh"}},c={2263.5,-5264.5,81,25}},
  },
}
