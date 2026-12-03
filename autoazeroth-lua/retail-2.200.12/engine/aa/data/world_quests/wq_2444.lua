-- aa/data/world_quests/wq_2444.lua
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
  mapId = 2444,
  q = {
    [87759]={i=113,o={{t=0,id=239434,n=10,s="wh"}},c={3519,-744,-173,25}},
    [88679]={i=113,o={{t=0,id=240349,n=10,s="wh"}},c={3915,16,-205,25}},
    [88992]={i=113,o={{t=0,id=240645,n=10,s="wh"},{t=0,id=240647,n=10,s="wh"}},c={3808,-1000,0,25}},
    [89267]={i=113,o={{t=0,id=241448,n=10,s="wh"},{t=0,id=241447,n=10,s="wh"},{t=0,id=242459,n=20,s="wh"}},c={3737,383.5,-209,46}},
    [89347]={i=278,o={{t=0,id=241472,n=1,s="wh"}},c={4535.5,-456,-69.5,25}},
    [89377]={i=113,o={{t=0,id=241570,n=10,s="wh"},{t=0,id=242481,n=10,s="wh"}},c={4146,-59,-336,25}},
    [91419]={i=113,o={{t=0,id=248261,n=10,s="wh"}},c={3808,-1000,0,25}},
    [92566]={i=109,o={{t=0,id=252328,n=12,s="wh"}},c={3103,-1385,-73,25}},
    [92571]={i=109,o={{t=0,id=252350,n=12,s="wh"}},c={3773,917,-136,25}},
    [92576]={i=109,o={{t=2,id=576478,n=6,s="wh"},{t=0,id=247802,n=1,s="wh"},{t=0,id=248005,n=1,s="wh"},{t=0,id=248081,n=1,s="wh"},{t=0,id=257877,n=1,s="wh"}},c={4715,-454,-80,25}},
    [93578]={i=109,o={{t=2,id=616568,n=15,s="wh"},{t=2,id=616570,n=15,s="wh"},{t=2,id=616575,n=9,s="wh"}},c={3258,-207,-208,25}},
  },
}
