-- aa/data/world_quests/wq_535.lua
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
  mapId = 535,
  q = {
    [34639]={i=0,o={{t=0,id=79409,n=1,s="tdb"},{t=0,id=79432,n=7,s="tdb"}},c={2487,1293,0,25}},
    [34660]={i=0,o={{t=0,id=79520,n=4,s="tdb"},{t=0,id=79544,n=6,s="tdb"}},c={904,2612,0,25}},
    [34667]={i=0,o={{t=0,id=79499,n=8,s="tdb"},{t=0,id=79503,n=10,s="tdb"},{t=0,id=88822,n=4,s="tdb"}},c={2007,3293,0,25}},
    [35236]={i=0,o={{t=0,id=75815,n=6,s="tdb"},{t=1,id=112994,n=20,s="tdb"}},c={3905,2435,0,25}},
    [35237]={i=0,o={{t=0,id=75815,n=6,s="tdb"},{t=1,id=112994,n=20,s="tdb"}},c={3115,1896,0,25}},
    [37421]={i=0,o={{t=0,id=80013,n=8,s="tdb"},{t=0,id=80072,n=6,s="tdb"}},c={3504,1347,0,25}},
    [37422]={i=0,o={{t=0,id=79335,n=6,s="tdb"},{t=0,id=79333,n=1,s="tdb"}},c={3289,853,0,25}},
  },
}
