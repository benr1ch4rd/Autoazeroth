-- aa/data/world_quests/wq_1164.lua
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
  mapId = 1164,
  q = {
    [50999]={i=119,o={{t=1,id=152505,n=20,s="tdb"}},c={-1126,772,0,25}},
    [51000]={i=119,o={{t=1,id=152506,n=20,s="tdb"}},c={-1126,772,0,25}},
    [51010]={i=124,o={{t=1,id=152541,n=20,s="tdb"}},c={-1126,772,0,25}},
    [51013]={i=124,o={{t=1,id=153051,n=20,s="tdb"}},c={-1126,771,0,25}},
    [51014]={i=121,o={{t=1,id=152576,n=20,s="tdb"}},c={-1126,771,0,25}},
    [52336]={i=118,o={{t=1,id=152497,n=3,s="tdb"}},c={-1126,771,0,25}},
    [52358]={i=123,o={{t=1,id=153439,n=2,s="tdb"}},c={-1126,772,0,25}},
    [52359]={i=123,o={{t=1,id=153440,n=2,s="tdb"}},c={-1126,771,0,25}},
    [52373]={i=122,o={{t=1,id=153573,n=3,s="tdb"}},c={-1126,771,0,25}},
    [52383]={i=109,o={{t=1,id=152543,n=20,s="tdb"}},c={-1126,771,0,25}},
    [52395]={i=126,o={{t=1,id=153664,n=3,s="tdb"}},c={-1126,770,0,25}},
    [52408]={i=125,o={{t=1,id=153705,n=5,s="tdb"}},c={-1126,771,0,25}},
    [52409]={i=125,o={{t=1,id=153704,n=5,s="tdb"}},c={-1126,771,0,25}},
    [52420]={i=117,o={{t=1,id=154168,n=3,s="tdb"}},c={-1126,771,0,25}},
    [52421]={i=117,o={{t=1,id=154169,n=3,s="tdb"}},c={-1126,771,0,25}},
    [52425]={i=121,o={{t=1,id=154707,n=2,s="tdb"}},c={-1126,771,0,25}},
  },
}
