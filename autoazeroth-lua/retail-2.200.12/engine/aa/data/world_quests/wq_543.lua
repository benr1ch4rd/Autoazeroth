-- aa/data/world_quests/wq_543.lua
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
  mapId = 543,
  q = {
    [34724]={i=0,o={{t=0,id=76534,n=12,s="tdb"},{t=0,id=76548,n=15,s="tdb"},{t=0,id=76496,n=1,s="tdb"}},c={5334,796,0,25}},
    [35881]={i=0,o={{t=0,id=83450,n=20,s="tdb"},{t=0,id=83467,n=8,s="tdb"},{t=0,id=83452,n=1,s="tdb"}},c={5249,983,0,25}},
    [36473]={i=0,o={{t=0,id=81786,n=25,s="tdb"},{t=0,id=85524,n=5,s="tdb"}},c={6080,1219,0,25}},
    [36476]={i=0,o={{t=0,id=85528,n=15,s="tdb"},{t=0,id=75091,n=10,s="tdb"},{t=0,id=85540,n=8,s="tdb"}},c={6739,1372,0,25}},
    [36480]={i=0,o={{t=0,id=81246,n=5,s="tdb"},{t=0,id=81775,n=20,s="tdb"},{t=0,id=85567,n=15,s="tdb"}},c={7020,1267,0,25}},
    [36500]={i=0,o={{t=0,id=81617,n=12,s="tdb"},{t=0,id=81634,n=1,s="tdb"},{t=0,id=85732,n=25,s="tdb"}},c={5615,1147,0,25}},
    [36504]={i=0,o={{t=0,id=81575,n=10,s="tdb"},{t=0,id=82062,n=1,s="tdb"},{t=0,id=81553,n=3,s="tdb"}},c={5237,1556,0,25}},
    [36520]={i=0,o={{t=0,id=85770,n=12,s="tdb"},{t=0,id=85810,n=6,s="tdb"},{t=0,id=85733,n=1,s="tdb"}},c={4611,1380,0,25}},
    [36563]={i=0,o={{t=0,id=85693,n=5,s="tdb"},{t=0,id=85786,n=25,s="tdb"}},c={5952,817,0,25}},
    [36564]={i=0,o={{t=0,id=82322,n=7,s="tdb"},{t=2,id=235903,n=10,s="tdb"},{t=0,id=82372,n=1,s="tdb"}},c={5855,103,0,25}},
    [36566]={i=0,o={{t=0,id=75819,n=20,s="tdb"},{t=2,id=235916,n=15,s="tdb"},{t=0,id=79623,n=1,s="tdb"},{t=0,id=79621,n=1,s="tdb"},{t=0,id=79626,n=1,s="tdb"}},c={5960,1797,0,25}},
    [36571]={i=0,o={{t=0,id=80744,n=12,s="tdb"},{t=0,id=85815,n=20,s="tdb"},{t=0,id=85807,n=6,s="tdb"}},c={6619,6,0,25}},
    [36603]={i=0,o={{t=0,id=85924,n=8,s="tdb"},{t=0,id=85960,n=15,s="tdb"},{t=0,id=85942,n=3,s="tdb"}},c={6610,1765,0,25}},
  },
}
