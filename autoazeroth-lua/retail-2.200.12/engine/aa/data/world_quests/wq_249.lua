-- aa/data/world_quests/wq_249.lua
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
  mapId = 249,
  q = {
    [28947]={i=0,o={{t=2,id=208093,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-9345,-868,121,25}},
    [28948]={i=0,o={{t=2,id=208094,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-9457,-840,107,25}},
    [57277]={i=0,o={{t=0,id=151628,n=1,s="wh"}},c={-10954,-2090,0,25}},
  },
}
