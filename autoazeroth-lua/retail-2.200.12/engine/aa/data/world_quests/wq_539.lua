-- aa/data/world_quests/wq_539.lua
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
  mapId = 539,
  q = {
    [34076]={i=0,o={{t=0,id=82196,n=6,s="tdb"},{t=0,id=82220,n=6,s="tdb"},{t=0,id=79148,n=3,s="tdb"}},c={-34,-740,0,25}},
    [34496]={i=0,o={{t=0,id=75483,n=12,s="tdb"},{t=0,id=82354,n=12,s="tdb"}},c={1089,-1870,0,25}},
    [34504]={i=0,o={{t=0,id=76382,n=12,s="tdb"},{t=0,id=74249,n=20,s="tdb"}},c={1165,674,0,25}},
    [34728]={i=0,o={{t=1,id=111559,n=14,s="tdb"},{t=0,id=79658,n=8,s="tdb"},{t=0,id=79681,n=1,s="tdb"}},c={-166,-1820,0,25}},
    [44579]={i=0,o={{t=0,id=114500,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={1053,-587,-36,25}},
    [44582]={i=0,o={{t=2,id=259871,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={1057,-593,-36,25}},
  },
}
