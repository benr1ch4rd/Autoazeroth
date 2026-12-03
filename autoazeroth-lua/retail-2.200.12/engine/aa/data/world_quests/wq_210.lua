-- aa/data/world_quests/wq_210.lua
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
  mapId = 210,
  q = {
    [11761]={i=0,o={{t=2,id=187944,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-14288,62,1,25}},
    [11801]={i=0,o={{t=2,id=187951,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-14377,116,1,25}},
    [11832]={i=0,o={{t=0,id=25915,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-14297,58,1,25}},
    [11837]={i=0,o={{t=0,id=25920,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-14369,120,1,25}},
    [44765]={i=130,o={{t=1,id=19807,n=40,s="tdb"}},c={-14437,474,0,25}},
  },
}
