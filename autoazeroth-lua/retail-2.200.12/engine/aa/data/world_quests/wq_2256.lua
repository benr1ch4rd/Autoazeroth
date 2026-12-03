-- aa/data/world_quests/wq_2256.lua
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
  mapId = 2256,
  q = {
    [81480]={i=0,o={{t=1,id=219228,n=6,s="tdb",c={-2314,-1901.5,0,342.5}}},c={-2314,-1901.5,0,342.5}},
    [81498]={i=0,o={{t=1,id=219254,n=4,s="tdb",c={-1223,-906.5,-1403.5,272}}},c={-1223,-906.5,-1403.5,272}},
    [81503]={i=0,o={{t=1,id=219350,n=1,s="tdb",c={-1848.5,-1468,-1502.5,700}}},c={-1848.5,-1468,-1502.5,700}},
  },
}
