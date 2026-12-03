-- aa/data/world_quests/wq_1698.lua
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
  mapId = 1698,
  q = {
    [59609]={i=0,o={{t=0,id=161904,n=1,s="wh"},{t=1,id=182254,n=1,s="wh"},{t=1,id=182272,n=1,s="wh"}},c={1816,-2510,1696.5,44}},
    [60110]={i=0,o={{t=0,id=167292,n=1,s="tdb"}},c={1837,-2468,3394,25}},
    [60111]={i=0,o={{t=0,id=167293,n=1,s="tdb"}},c={1859,-2499,0,25}},
    [60363]={i=271,o={{t=1,id=179321,n=3,s="tdb"}},c={1829,-2526,3385,25}},
    [60371]={i=271,o={{t=1,id=179320,n=3,s="tdb"}},c={1829.5,-2525.5,1692,25}},
    [60376]={i=271,o={{t=1,id=179317,n=3,s="tdb"}},c={1846.5,-2549,1692.5,25}},
    [60379]={i=271,o={{t=1,id=179318,n=3,s="tdb"}},c={1829,-2526,3385,25}},
    [60416]={i=271,o={{t=1,id=179327,n=3,s="tdb"}},c={1829,-2526,3385,25}},
    [60455]={i=271,o={{t=0,id=176536,n=3,s="tdb"}},c={1785,-2502,3395,25}},
    [60459]={i=271,o={{t=1,id=184561,n=150,s="tdb"}},c={1785,-2502,3394,25}},
    [63690]={i=0,o={{t=0,id=171933,n=1,s="wh"}},c={1985,-2547,3373,25}},
    [65152]={i=0,o={{t=0,id=167293,n=1,s="tdb"}},c={1859,-2499,0,25}},
  },
}
