-- aa/data/world_quests/wq_21.lua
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
  mapId = 21,
  q = {
    [11580]={i=0,o={{t=2,id=187559,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={586,1366,90,25}},
    [11584]={i=0,o={{t=0,id=25939,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={597,1365,89,25}},
    [78178]={i=0,o={{t=0,id=212131,n=1,s="tdb",c={-354,1703,0,25}},{t=0,id=212132,n=1,s="tdb",c={-353,1704,0,25}},{t=0,id=210905,n=1,s="tdb"}},c={-369.5,1660,10.5,44}},
  },
}
