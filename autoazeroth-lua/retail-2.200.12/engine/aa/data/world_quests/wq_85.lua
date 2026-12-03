-- aa/data/world_quests/wq_85.lua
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
  mapId = 85,
  q = {
    [11886]={i=0,o={{t=1,id=35277,n=1,s="tdb"}},c={2047,-4328,95,25}},
    [11966]={i=0,o={{t=1,id=35725,n=1,s="tdb"}},c={2044,-4337,95,25}},
    [76308]={i=0,o={{t=3,id=206271,n=1,s="tdb"},{t=0,id=206268,n=1,s="tdb"}},c={1600,-4358,21,25}},
    [81888]={i=0,o={{t=0,id=221890,n=1,s="wh"}},c={1564,-4192,54,25}},
    [81889]={i=0,o={{t=3,id=167032,n=1,s="tdb",c={1557,-4217,56,25}}},c={1559,-4204.5,55,25}},
    [82080]={i=0,o={{t=0,id=222680,n=20,s="tdb"}},c={1989,-4315,25,25}},
    [82087]={i=0,o={{t=0,id=222680,n=5,s="tdb"}},c={1989,-4315,25,25}},
    [82105]={i=0,o={{t=0,id=222680,n=5,s="tdb"}},c={2055,-4317,96,25}},
    [82109]={i=0,o={{t=0,id=222680,n=20,s="tdb"}},c={2055,-4317,96,25}},
    [82672]={i=0,o={{t=0,id=224334,n=1,s="wh"}},c={1581,-4336,22,25}},
    [84424]={i=0,o={{t=0,id=229075,n=1,s="tdb"},{t=1,id=229165,n=1,s="tdb"},{t=0,id=229085,n=1,s="tdb"}},c={1557,-4217,56,25}},
    [85026]={i=0,o={{t=0,id=167032,n=1,s="tdb"}},c={1557,-4217,56,25}},
    [90961]={i=0,o={{t=0,id=246603,n=1,s="wh"},{t=0,id=246596,n=1,s="wh"}},c={1564,-4192,54,25}},
    [94444]={i=0,o={{t=0,id=167032,n=1,s="wh"}},c={1564,-4192,54,25}},
  },
}
