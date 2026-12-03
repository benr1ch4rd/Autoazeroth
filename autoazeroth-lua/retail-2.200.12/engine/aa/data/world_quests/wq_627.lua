-- aa/data/world_quests/wq_627.lua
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
  mapId = 627,
  q = {
    [41236]={i=0,o={{t=1,id=135513,n=8,s="wh"},{t=1,id=135514,n=2,s="wh"}},c={-759,4431,0,25}},
    [41638]={i=116,o={{t=1,id=123893,n=1,s="tdb"}},c={-843,4597,0,25}},
    [41644]={i=117,o={{t=1,id=128878,n=1,s="tdb"}},c={-843,4597,0,25}},
    [41650]={i=121,o={{t=1,id=126990,n=1,s="tdb"}},c={-843,4596,0,25}},
    [41656]={i=125,o={{t=1,id=130225,n=1,s="tdb"}},c={-843,4597,0,25}},
    [41662]={i=118,o={{t=1,id=127836,n=1,s="tdb"}},c={-843,4597,0,25}},
    [41668]={i=126,o={{t=1,id=128989,n=1,s="tdb"}},c={-843,4597,0,25}},
    [41674]={i=123,o={{t=1,id=128547,n=1,s="tdb"}},c={-844,4597,0,25}},
    [41680]={i=122,o={{t=1,id=132515,n=1,s="tdb"}},c={-843,4597,0,25}},
    [46134]={i=125,o={{t=0,id=118825,n=1,s="tdb"}},c={-772,4544,731,25}},
    [46135]={i=125,o={{t=0,id=118825,n=1,s="tdb"}},c={-772,4544,731,25}},
    [46136]={i=125,o={{t=0,id=118825,n=1,s="tdb"}},c={-772,4544,731,25}},
    [46137]={i=125,o={{t=0,id=118825,n=1,s="tdb"}},c={-772,4544,731,25}},
    [46138]={i=125,o={{t=0,id=118825,n=1,s="tdb"}},c={-772,4544,731,25}},
    [46139]={i=125,o={{t=0,id=118825,n=1,s="tdb"}},c={-772,4544,731,25}},
  },
}
