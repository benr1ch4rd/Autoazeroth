-- aa/data/world_quests/wq_102.lua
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
  mapId = 102,
  q = {
    [11758]={i=0,o={{t=2,id=187941,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={188,6025,22,25}},
    [11787]={i=0,o={{t=2,id=187975,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={201,7687,23,25}},
    [11829]={i=0,o={{t=0,id=25912,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={194,6017,23,25}},
    [11863]={i=0,o={{t=0,id=25947,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={205,7693,23,25}},
  },
}
