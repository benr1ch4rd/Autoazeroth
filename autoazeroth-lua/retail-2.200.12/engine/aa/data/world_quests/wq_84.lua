-- aa/data/world_quests/wq_84.lua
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
  mapId = 84,
  q = {
    [11886]={i=0,o={{t=1,id=35277,n=1,s="tdb"}},c={-8833.5,892,98,25}},
    [11964]={i=0,o={{t=1,id=35725,n=1,s="tdb"}},c={-8833,862,99,25}},
    [58146]={i=0,o={{t=0,id=160561,n=1,s="tdb"}},c={-8173,801,74,25}},
    [58147]={i=0,o={{t=3,id=167032,n=1,s="tdb",c={-8196,745,77,25}}},c={-8187,773,75.5,28}},
    [76308]={i=0,o={{t=3,id=206271,n=1,s="tdb"},{t=0,id=206268,n=1,s="tdb"}},c={-8835,838,100,25}},
    [78177]={i=0,o={{t=0,id=213926,n=1,s="tdb",c={-8340,1107,57,25}},{t=0,id=214554,n=1,s="tdb"},{t=0,id=210905,n=1,s="tdb"}},c={-8340,1107,28.5,25}},
    [81886]={i=0,o={{t=0,id=221890,n=1,s="wh"}},c={-8173,801,74,25}},
    [81887]={i=0,o={{t=3,id=167032,n=1,s="tdb",c={-8196,745,78,25}}},c={-8187,773,76,28}},
    [82080]={i=0,o={{t=0,id=222680,n=20,s="tdb"}},c={-8842,851.5,99,25}},
    [82087]={i=0,o={{t=0,id=222680,n=5,s="tdb"}},c={-8842,852.5,99,25}},
    [82672]={i=0,o={{t=0,id=224334,n=1,s="wh"}},c={-8818,859,99,25}},
    [84424]={i=0,o={{t=0,id=229075,n=1,s="tdb"},{t=1,id=229165,n=1,s="tdb"},{t=0,id=229085,n=1,s="tdb"}},c={-8196,745,78,25}},
    [85026]={i=0,o={{t=0,id=167032,n=1,s="tdb"}},c={-8196,745,78,25}},
    [90961]={i=0,o={{t=0,id=246603,n=1,s="wh"},{t=0,id=246596,n=1,s="wh"}},c={-8173,801,74,25}},
    [92845]={i=0,o={{t=0,id=253181,n=1,s="wh"}},c={-8832,565,95,25}},
    [94445]={i=0,o={{t=0,id=167032,n=1,s="wh"}},c={-8173,801,74,25}},
  },
}
