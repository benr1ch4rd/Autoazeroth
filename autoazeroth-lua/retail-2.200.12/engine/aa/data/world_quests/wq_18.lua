-- aa/data/world_quests/wq_18.lua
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
  mapId = 18,
  q = {
    [11786]={i=0,o={{t=2,id=187559,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2279,456,34,25}},
    [11862]={i=0,o={{t=0,id=25946,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={2278,447,34,25}},
    [11966]={i=0,o={{t=1,id=35725,n=1,s="tdb"}},c={1825,224,60,25}},
    [86842]={i=0,o={{t=0,id=253953,n=1,s="wh"},{t=0,id=242627,n=1,s="wh",c={2843,-693,139,25}},{t=0,id=240714,n=1,s="wh"},{t=0,id=248044,n=1,s="wh"}},c={2843,-693,139,25}},
  },
}
