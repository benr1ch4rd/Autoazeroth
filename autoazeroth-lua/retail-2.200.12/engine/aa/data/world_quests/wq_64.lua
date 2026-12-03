-- aa/data/world_quests/wq_64.lua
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
  mapId = 64,
  q = {
    [45806]={i=109,o={{t=0,id=118140,n=1,s="tdb"},{t=0,id=118141,n=1,s="tdb"},{t=0,id=118143,n=1,s="tdb"},{t=0,id=118144,n=1,s="tdb"}},c={-6062,-3964,0,437}},
    [45808]={i=109,o={{t=0,id=118074,n=1,s="tdb"}},c={-6450,-4139,0,25}},
    [45809]={i=109,o={{t=1,id=143933,n=10,s="tdb"},{t=1,id=143932,n=6,s="tdb"},{t=1,id=143934,n=1,s="tdb"}},c={-5993,-4346,9,25}},
    [45810]={i=109,o={{t=1,id=143951,n=1,s="tdb"},{t=1,id=143950,n=1,s="tdb"},{t=1,id=143952,n=1,s="tdb"}},c={-6607,-3583,0,25}},
    [45811]={i=109,o={{t=1,id=144033,n=1,s="tdb"},{t=1,id=144032,n=1,s="tdb"},{t=1,id=144034,n=1,s="tdb"}},c={-5718,-3488,0,25}},
  },
}
