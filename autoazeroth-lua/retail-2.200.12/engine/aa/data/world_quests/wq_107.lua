-- aa/data/world_quests/wq_107.lua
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
  mapId = 107,
  q = {
    [11750]={i=0,o={{t=2,id=187933,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-2526,7552,-2,25}},
    [11778]={i=0,o={{t=2,id=187966,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-1211,7474,22,25}},
    [11821]={i=0,o={{t=0,id=25937,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-2517,7555,-2,25}},
    [11854]={i=0,o={{t=0,id=25937,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-1216,7483,22,25}},
  },
}
