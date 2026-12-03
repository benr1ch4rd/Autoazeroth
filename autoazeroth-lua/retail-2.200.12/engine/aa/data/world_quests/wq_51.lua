-- aa/data/world_quests/wq_51.lua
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
  mapId = 51,
  q = {
    [11737]={i=0,o={{t=2,id=187920,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-10951,-3218,0,25}},
    [11781]={i=0,o={{t=2,id=187969,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-9772,-4005,22,25}},
    [11808]={i=0,o={{t=0,id=25890,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-10947,-3228,0,25}},
    [11857]={i=0,o={{t=0,id=25941,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-9766,-3996,23,25}},
    [28916]={i=0,o={{t=2,id=207988,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-9778,-3842,23,25}},
    [28929]={i=0,o={{t=0,id=51602,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-9799,-3843,23,25}},
  },
}
