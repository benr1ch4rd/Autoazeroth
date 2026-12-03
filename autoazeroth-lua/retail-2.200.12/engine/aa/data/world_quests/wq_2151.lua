-- aa/data/world_quests/wq_2151.lua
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
  mapId = 2151,
  q = {
    [72952]={i=0,o={{t=0,id=200040,n=1,s="tdb"},{t=0,id=201490,n=1,s="tdb"},{t=0,id=200043,n=1,s="tdb"}},c={6592,-2258,36,25}},
    [72953]={i=0,o={{t=0,id=200040,n=1,s="tdb"},{t=0,id=200262,n=1,s="tdb"},{t=0,id=200349,n=1,s="tdb"},{t=0,id=200043,n=1,s="tdb"},{t=0,id=201692,n=1,s="tdb"},{t=0,id=202221,n=1,s="tdb"}},c={6592,-2258,36,25}},
    [72954]={i=0,o={{t=0,id=200040,n=1,s="tdb"},{t=0,id=200260,n=1,s="tdb"},{t=0,id=200043,n=1,s="tdb"},{t=0,id=202437,n=1,s="tdb"}},c={6592,-2258,36,25}},
    [72955]={i=0,o={{t=0,id=200040,n=1,s="tdb"},{t=0,id=200067,n=1,s="tdb"},{t=0,id=200043,n=1,s="tdb"}},c={6592,-2258,36,25}},
    [73078]={i=281,o={{t=0,id=200183,n=1,s="tdb"}},c={6209,-4397,104,25}},
    [73079]={i=281,o={{t=0,id=200212,n=1,s="tdb"}},c={6207,-2359,152,25}},
    [73080]={i=281,o={{t=0,id=200236,n=1,s="tdb"}},c={6628,-3805,147,25}},
    [73082]={i=281,o={{t=0,id=200247,n=1,s="tdb"}},c={5651,-3831,11,25}},
    [73083]={i=281,o={{t=0,id=200316,n=1,s="tdb"}},c={7761,-2816,41,25}},
    [73084]={i=281,o={{t=0,id=200417,n=1,s="tdb"}},c={6381,-3182,248,25}},
    [74377]={i=0,o={{t=0,id=200907,n=1,s="tdb"}},c={5729,-2638,2,25}},
    [78661]={i=109,o={{t=0,id=213249,n=2,s="tdb"},{t=0,id=213250,n=1,s="tdb",c={7767,-1622.5,0,186.5}},{t=0,id=213251,n=1,s="tdb"},{t=0,id=213252,n=1,s="tdb"},{t=0,id=213253,n=1,s="tdb"},{t=0,id=213254,n=1,s="tdb"}},c={7767,-1622.5,35,186.5}},
    [78662]={i=109,o={{t=0,id=213255,n=1,s="tdb",c={7758,-1576,9,25}}},c={7760,-1576,4.5,25}},
  },
}
