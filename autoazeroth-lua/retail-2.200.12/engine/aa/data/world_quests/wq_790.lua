-- aa/data/world_quests/wq_790.lua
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
  mapId = 790,
  q = {
    [43798]={i=136,o={{t=0,id=111573,n=1,s="tdb"}},c={-3428,4592,0,25}},
    [43801]={i=136,o={{t=0,id=111648,n=5,s="tdb"},{t=0,id=111647,n=15,s="tdb"}},c={-3234,4427,0,25}},
    [43802]={i=136,o={{t=0,id=111644,n=3,s="tdb"},{t=0,id=111641,n=20,s="tdb"}},c={-3475,4663,0,25}},
    [43803]={i=136,o={{t=0,id=111646,n=2,s="tdb"},{t=0,id=111645,n=12,s="tdb"}},c={-3433,4010,0,25}},
    [43804]={i=136,o={{t=0,id=111632,n=15,s="tdb"}},c={-3779,4491,0,25}},
    [43805]={i=136,o={{t=0,id=111632,n=6,s="tdb"},{t=0,id=111633,n=6,s="tdb"}},c={-3741,4462,0,25}},
  },
}
