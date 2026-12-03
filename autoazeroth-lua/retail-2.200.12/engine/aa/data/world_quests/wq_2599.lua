-- aa/data/world_quests/wq_2599.lua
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
  mapId = 2599,
  q = {
    [95392]={i=296,o={{t=0,id=267853,n=1,s="wh"},{t=0,id=261071,n=10,s="wh"},{t=0,id=261082,n=50,s="wh"},{t=0,id=261085,n=20,s="wh"},{t=0,id=261084,n=13,s="wh"},{t=0,id=261086,n=7,s="wh"}},c={-4043,577,0,25}},
    [95393]={i=296,o={{t=2,id=639440,n=20,s="wh"},{t=2,id=639438,n=17,s="wh"},{t=0,id=261164,n=20,s="wh"},{t=0,id=261165,n=34,s="wh"},{t=0,id=261191,n=25,s="wh"}},c={-4239,438,0,25}},
    [95394]={i=296,o={{t=0,id=261994,n=10,s="wh"}},c={-4065,714,0,25}},
    [95395]={i=296,o={{t=0,id=262272,n=1,s="wh"},{t=0,id=261007,n=1,s="wh"},{t=0,id=261082,n=1,s="wh"},{t=0,id=262346,n=1,s="wh"},{t=0,id=263816,n=1,s="wh"}},c={-4065,712,0,25}},
    [95396]={i=296,o={{t=0,id=263364,n=1,s="wh"}},c={-3982,722,32,25}},
    [95397]={i=296,o={{t=0,id=263788,n=25,s="wh"},{t=0,id=263816,n=100,s="wh"},{t=0,id=263815,n=34,s="wh"},{t=0,id=263818,n=34,s="wh"},{t=0,id=263819,n=20,s="wh"}},c={-3926,575,8,25}},
    [95398]={i=296,o={{t=0,id=262438,n=1,s="wh"},{t=0,id=264391,n=1,s="wh"},{t=0,id=262440,n=10,s="wh"},{t=0,id=262441,n=1,s="wh"},{t=0,id=262442,n=1,s="wh"}},c={-4272,548,49,25}},
    [95399]={i=296,o={{t=2,id=639005,n=1,s="wh"},{t=0,id=264389,n=1,s="wh"},{t=2,id=638871,n=1,s="wh"}},c={-4267,549,50,25}},
    [95400]={i=296,o={{t=2,id=642695,n=1,s="wh"},{t=0,id=262112,n=1,s="wh"},{t=0,id=262113,n=1,s="wh"},{t=0,id=262130,n=1,s="wh"},{t=0,id=262133,n=1,s="wh"}},c={-4040,575,1,25}},
    [95401]={i=296,o={{t=0,id=261070,n=1,s="wh"},{t=0,id=263732,n=1,s="wh"},{t=0,id=267850,n=1,s="wh"},{t=0,id=267851,n=1,s="wh"}},c={-4203,676,19,25}},
    [95402]={i=296,o={{t=0,id=263332,n=1,s="wh"}},c={-4116,514,1,25}},
    [95403]={i=296,o={{t=0,id=263402,n=1,s="wh"},{t=0,id=263410,n=10,s="wh"}},c={-4214,757,37,25}},
    [95404]={i=296,o={{t=0,id=260961,n=20,s="wh"}},c={-4027,505,3,25}},
    [95572]={i=283,o={{t=0,id=261541,n=10,s="wh"}},c={-4044,570,0,25}},
    [95815]={i=283,o={{t=0,id=262746,n=1,s="wh"},{t=0,id=262745,n=1,s="wh"}},c={-4234,587,0,25}},
    [96295]={i=289,o={{t=0,id=265527,n=1,s="wh"},{t=0,id=261072,n=1,s="wh"}},c={-4317,549,50,25}},
    [96400]={i=296,o={{t=0,id=265503,n=1,s="wh"},{t=0,id=264975,n=1,s="wh"},{t=0,id=264974,n=30,s="wh"}},c={-4186,614,19,25}},
    [96433]={i=283,o={{t=0,id=265072,n=1,s="wh"}},c={-3882,616,10,25}},
    [96496]={i=0,o={{t=0,id=265441,n=1,s="wh"},{t=0,id=265435,n=1,s="wh"},{t=0,id=265442,n=1,s="wh"},{t=0,id=265436,n=1,s="wh"}},c={-3886,458,15,25}},
    [96497]={i=0,o={{t=0,id=265440,n=1,s="wh"},{t=0,id=265437,n=1,s="wh"},{t=0,id=265439,n=1,s="wh"},{t=0,id=265438,n=1,s="wh"}},c={-3886,458,15,25}},
    [96611]={i=283,o={{t=0,id=265829,n=8,s="wh"}},c={-4028,675,31,25}},
    [96617]={i=283,o={{t=0,id=265829,n=8,s="wh"}},c={-4245,566,51,25}},
    [96618]={i=283,o={{t=0,id=265829,n=8,s="wh"}},c={-4095,538,40,25}},
    [96941]={i=289,o={{t=0,id=265527,n=1,s="wh"},{t=0,id=261072,n=1,s="wh"}},c={-4308,548,50,25}},
    [97256]={i=0,o={{t=1,id=277554,n=4,s="wh"}},c={-3888,456,15,25}},
  },
}
