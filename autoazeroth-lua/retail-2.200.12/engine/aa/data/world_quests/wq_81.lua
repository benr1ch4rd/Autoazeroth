-- aa/data/world_quests/wq_81.lua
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
  mapId = 81,
  q = {
    [45651]={i=137,o={{t=0,id=15339,n=1,s="tdb"}},c={-8426,1502,0,25}},
    [45654]={i=137,o={{t=0,id=15727,n=1,s="tdb"}},c={-8192,2047,0,25}},
    [45655]={i=111,o={{t=0,id=117491,n=1,s="tdb"}},c={-6472,1074,0,25}},
    [45656]={i=109,o={{t=0,id=15209,n=4,s="tdb"}},c={-7329.5,1520,0,572.5}},
    [45657]={i=113,o={{t=0,id=117587,n=5,s="tdb"}},c={-7403,1031,0,25}},
    [45674]={i=111,o={{t=0,id=117490,n=1,s="tdb"}},c={-7812,682,0,25}},
    [45675]={i=111,o={{t=0,id=117489,n=1,s="tdb"}},c={-7310,1662,0,25}},
    [45736]={i=137,o={{t=0,id=15339,n=1,s="tdb"}},c={-8426,1502,0,25}},
    [45737]={i=137,o={{t=0,id=15727,n=1,s="tdb"}},c={-8192,2047,0,25}},
    [45738]={i=111,o={{t=0,id=117491,n=1,s="tdb"}},c={-6472,1074,0,25}},
    [45739]={i=109,o={{t=0,id=15209,n=4,s="tdb"}},c={-7329.5,1520,0,572.5}},
    [45740]={i=113,o={{t=0,id=117587,n=5,s="tdb"}},c={-7403,1031,0,25}},
    [45741]={i=111,o={{t=0,id=117490,n=1,s="tdb"}},c={-7812,682,0,25}},
    [45742]={i=111,o={{t=0,id=117489,n=1,s="tdb"}},c={-7310,1662,0,25}},
  },
}
