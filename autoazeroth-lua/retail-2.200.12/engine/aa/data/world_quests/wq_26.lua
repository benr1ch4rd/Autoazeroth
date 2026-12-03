-- aa/data/world_quests/wq_26.lua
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
  mapId = 26,
  q = {
    [11755]={i=0,o={{t=2,id=187559,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={188,-2133,103,25}},
    [11784]={i=0,o={{t=2,id=187972,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-448,-4528,9,25}},
    [11826]={i=0,o={{t=0,id=25908,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={182,-2127,103,25}},
    [11860]={i=0,o={{t=0,id=25944,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-457,-4526,10,25}},
  },
}
