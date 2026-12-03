-- aa/data/world_quests/wq_50.lua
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
  mapId = 50,
  q = {
    [28910]={i=0,o={{t=2,id=207982,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-12747,-377,13,25}},
    [28911]={i=0,o={{t=2,id=207983,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-12433,75,5,25}},
    [28922]={i=0,o={{t=0,id=51574,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-12755.5,-388,13.5,25}},
    [28924]={i=0,o={{t=0,id=51582,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-12420,73,5,25}},
  },
}
