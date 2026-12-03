-- aa/data/world_quests/wq_2216.lua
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
  mapId = 2216,
  q = {
    [81472]={i=0,o={{t=2,id=439339,n=1,s="tdb",c={-2154,-1098,-1325,25}}},c={-2154,-1098,-1325,25}},
    [81476]={i=0,o={{t=0,id=220917,n=1,s="tdb",c={-2586,-760,-1260,25}}},c={-2586,-760,-1260,25}},
    [81477]={i=0,o={{t=2,id=439474,n=4,s="tdb",c={-2145,-905,0,187}}},c={-2145,-905,0,187}},
    [81490]={i=0,o={{t=0,id=221203,n=1,s="tdb",c={-2377,-736,-1323,25}}},c={-2377,-736,-1323,25}},
    [81491]={i=0,o={{t=2,id=439531,n=6,s="tdb",c={-2141.5,-950.5,-1298.5,97.5}}},c={-2141.5,-950.5,-1298.5,97.5}},
    [81496]={i=0,o={{t=1,id=219226,n=6,s="tdb",c={-2331.5,-853.5,0,265.5}}},c={-2331.5,-853.5,0,265.5}},
    [81906]={i=0,o={{t=0,id=222226,n=1,s="tdb"}},c={-2227,-807,-1330,25}},
  },
}
