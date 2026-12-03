-- aa/data/world_quests/wq_830.lua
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
  mapId = 830,
  q = {
    [47496]={i=109,o={{t=0,id=123964,n=3,s="tdb"},{t=0,id=124015,n=1,s="tdb"},{t=0,id=121987,n=8,s="tdb"}},c={1969,1435,0,25}},
    [47507]={i=136,o={{t=0,id=125824,n=1,s="tdb"}},c={2237,1926,0,25}},
    [47542]={i=136,o={{t=0,id=120393,n=1,s="tdb"}},c={778,1609,0,25}},
    [47551]={i=109,o={{t=0,id=122942,n=3,s="tdb"},{t=0,id=122937,n=5,s="tdb"}},c={1267,1747,0,25}},
    [47563]={i=109,o={{t=0,id=119383,n=12,s="tdb"},{t=0,id=122974,n=6,s="tdb"}},c={1265,1731,0,25}},
    [47624]={i=109,o={{t=1,id=151061,n=12,s="tdb"},{t=0,id=124452,n=1,s="tdb"}},c={1004,1174,0,25}},
    [47625]={i=109,o={{t=0,id=123130,n=8,s="tdb"},{t=0,id=122834,n=1,s="tdb"}},c={1108,1169,0,25}},
    [47646]={i=109,o={{t=0,id=123076,n=10,s="tdb"},{t=0,id=123089,n=3,s="tdb"}},c={1071,1298,0,25}},
    [47712]={i=109,o={{t=1,id=151188,n=10,s="tdb"},{t=0,id=125934,n=1,s="tdb"},{t=0,id=125880,n=1,s="tdb"},{t=0,id=123569,n=1,s="tdb"}},c={728,2085,0,25}},
    [47720]={i=109,o={{t=0,id=119606,n=12,s="tdb"}},c={769,1591,0,25}},
    [47724]={i=109,o={{t=0,id=123049,n=1,s="tdb"},{t=0,id=128719,n=1,s="tdb"},{t=0,id=128720,n=1,s="tdb"},{t=0,id=123048,n=3,s="tdb"},{t=0,id=123065,n=3,s="tdb"},{t=0,id=123066,n=3,s="tdb"}},c={769,1589,0,25}},
    [47728]={i=136,o={{t=0,id=123689,n=1,s="tdb"}},c={640,1741,0,25}},
    [47953]={i=136,o={{t=0,id=124804,n=1,s="tdb"}},c={1256,1187,0,25}},
    [48091]={i=136,o={{t=0,id=125388,n=1,s="tdb"}},c={2166,1513,0,25}},
    [48192]={i=136,o={{t=0,id=125479,n=1,s="tdb"}},c={642,1168,0,25}},
    [48282]={i=136,o={{t=0,id=125820,n=1,s="tdb"}},c={916,2208,0,25}},
    [48284]={i=109,o={{t=0,id=123109,n=30,s="tdb"}},c={969,2488,0,25}},
    [48285]={i=109,o={{t=0,id=122833,n=30,s="tdb"}},c={786,2573,0,25}},
    [48286]={i=109,o={{t=1,id=129749,n=40,s="tdb"}},c={990,2495,0,25}},
    [48287]={i=109,o={{t=0,id=126766,n=1,s="tdb"},{t=0,id=126784,n=1,s="tdb"},{t=0,id=126785,n=1,s="tdb"}},c={957,2435,0,25}},
    [48318]={i=118,o={{t=1,id=151608,n=2,s="tdb"}},c={997,1678,0,25}},
    [48323]={i=118,o={{t=1,id=151609,n=2,s="tdb"}},c={1000,1682,0,25}},
    [48337]={i=119,o={{t=1,id=151565,n=40,s="tdb"}},c={997,1678,0,25}},
    [48338]={i=109,o={{t=1,id=151565,n=40,s="tdb"}},c={1000,1682,0,25}},
    [48502]={i=136,o={{t=0,id=126419,n=1,s="tdb"}},c={1843,1129,0,25}},
    [48509]={i=136,o={{t=0,id=122912,n=1,s="tdb"}},c={864,2518,0,25}},
    [48510]={i=136,o={{t=0,id=122911,n=1,s="tdb"}},c={1162,2350,0,25}},
    [48511]={i=136,o={{t=0,id=124775,n=1,s="tdb"}},c={1163,2174,0,25}},
    [48512]={i=136,o={{t=0,id=123464,n=1,s="tdb"}},c={1818,1814,0,25}},
    [48592]={i=109,o={{t=0,id=124987,n=1,s="tdb"},{t=0,id=125184,n=60,s="tdb"},{t=0,id=126741,n=3,s="tdb"}},c={1476,1518,0,25}},
    [48614]={i=109,o={{t=0,id=125109,n=20,s="tdb"},{t=0,id=126857,n=5,s="tdb"}},c={1771,1699,0,25}},
    [48615]={i=109,o={{t=0,id=126871,n=6,s="tdb"}},c={1875,1503,0,25}},
  },
}
