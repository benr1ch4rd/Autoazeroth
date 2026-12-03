-- aa/data/world_quests/wq_217.lua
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
  mapId = 217,
  q = {
    [78177]={i=0,o={{t=0,id=213926,n=1,s="tdb"},{t=0,id=214554,n=1,s="tdb",c={-1292,2131,0,25}},{t=0,id=210905,n=1,s="tdb",c={-1289,2137,0,25}}},c={-1290.5,2134,3,25}},
    [78178]={i=0,o={{t=0,id=212131,n=1,s="tdb"},{t=0,id=212132,n=1,s="tdb"},{t=0,id=210905,n=1,s="tdb",c={-1291,2135,5,25}}},c={-1312.5,2129,5.5,25}},
    [78180]={i=0,o={{t=0,id=212189,n=10,s="tdb",c={-1621.5,1918,18,91}}},c={-1511,1980.5,18,221}},
    [78181]={i=0,o={{t=0,id=211231,n=1,s="tdb",c={-1642,1904,30,25}}},c={-1511.5,2004.5,18,220.5}},
    [78183]={i=0,o={{t=0,id=211919,n=12,s="tdb",c={-1718.5,1639.5,21,75.5}}},c={-1714.5,1639.5,11,79.5}},
  },
}
