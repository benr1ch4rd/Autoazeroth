-- aa/data/world_quests/wq_2085.lua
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
  mapId = 2085,
  q = {
    [69928]={i=112,o={{t=0,id=193533,n=1,s="tdb"}},c={-1598,-2788,0,25}},
    [74451]={i=0,o={{t=0,id=201542,n=1,s="tdb"}},c={-1063,-2954,1039,25}},
    [74452]={i=0,o={{t=0,id=201543,n=1,s="tdb"}},c={-1605,-2711,1116,25}},
    [74453]={i=0,o={{t=0,id=201562,n=1,s="tdb"}},c={-848,-2662,1104,25}},
    [74454]={i=0,o={{t=0,id=201545,n=1,s="tdb"}},c={-1219,-2626,1032,25}},
  },
}
