-- aa/data/world_quests/wq_542.lua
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
  mapId = 542,
  q = {
    [35649]={i=0,o={{t=0,id=85219,n=1,s="tdb"},{t=2,id=233035,n=3,s="tdb"},{t=0,id=85429,n=5,s="tdb"},{t=0,id=82130,n=20,s="tdb"}},c={-364,2651,0,25}},
    [36660]={i=0,o={{t=0,id=86149,n=15,s="tdb"},{t=0,id=86159,n=6,s="tdb"},{t=0,id=86076,n=1,s="tdb"},{t=0,id=86135,n=1,s="tdb"},{t=0,id=86138,n=1,s="tdb"}},c={-1519,1775,0,25}},
    [36792]={i=0,o={{t=0,id=86399,n=25,s="tdb"},{t=0,id=86294,n=12,s="tdb"},{t=0,id=86524,n=6,s="tdb"},{t=0,id=86455,n=1,s="tdb"},{t=0,id=86461,n=1,s="tdb"},{t=0,id=86482,n=1,s="tdb"}},c={168,2862,0,25}},
  },
}
