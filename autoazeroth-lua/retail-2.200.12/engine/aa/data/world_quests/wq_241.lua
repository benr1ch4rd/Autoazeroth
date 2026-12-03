-- aa/data/world_quests/wq_241.lua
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
  mapId = 241,
  q = {
    [28943]={i=0,o={{t=2,id=208089,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-3151,-4922,132,25}},
    [28944]={i=0,o={{t=2,id=208090,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-3786,-5245,37,25}},
    [28945]={i=0,o={{t=0,id=51650,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-3174,-4929,131,25}},
    [28946]={i=0,o={{t=0,id=51651,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-3779,-5237,37,25}},
    [86939]={i=109,o={{t=0,id=254580,n=6,s="tdb",c={-3208,-4507.5,0,271}}},c={-3208,-4507.5,58.5,271}},
    [86941]={i=109,o={{t=1,id=235666,n=6,s="tdb",c={-3235,-5494.5,62,174.5}}},c={-3235,-5494.5,62,174.5}},
    [86948]={i=109,o={{t=0,id=46327,n=8,s="tdb",c={-4689.5,-4299.5,361,595.5}}},c={-4689.5,-4299.5,361,595.5}},
    [86951]={i=109,o={{t=0,id=254573,n=3,s="wh",c={-4683,-4476.5,397.5,334}},{t=2,id=206018,n=1,s="wh",c={-5021,-4782,470,25}},{t=2,id=206017,n=1,s="wh",c={-4974,-4455,335,25}},{t=2,id=206019,n=1,s="wh",c={-4344,-4160,330,25}}},c={-4682.5,-4471,397.5,338.5}},
    [86957]={i=109,o={{t=0,id=237730,n=8,s="wh",c={-2759,-4659,0,193}},{t=0,id=45334,n=1,s="wh",c={-2756.5,-4657.5,190,193.5}},{t=0,id=45359,n=1,s="wh"},{t=0,id=45360,n=1,s="wh"}},c={-2758.5,-4658,103,194}},
    [86959]={i=109,o={{t=2,id=509426,n=8,s="tdb",c={-4540.5,-4576,190,231.5}}},c={-4540.5,-4576,190,231.5}},
    [91776]={i=109,o={{t=0,id=248627,n=4,s="wh",c={-4228,-3370.5,231.5,38}},{t=0,id=248467,n=1,s="wh"},{t=0,id=248711,n=1,s="wh"},{t=0,id=248712,n=1,s="wh"},{t=0,id=248713,n=1,s="wh"}},c={-4228,-3370.5,231.5,38}},
    [91778]={i=109,o={{t=1,id=248205,n=100,s="wh",c={-5312,-4343,404,215}}},c={-5312,-4343,404,215}},
  },
}
