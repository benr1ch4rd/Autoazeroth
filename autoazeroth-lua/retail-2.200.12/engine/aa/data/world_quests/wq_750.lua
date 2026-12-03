-- aa/data/world_quests/wq_750.lua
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
  mapId = 750,
  q = {
    [41206]={i=120,o={{t=1,id=123918,n=40,s="tdb"}},c={4112,4446,0,25}},
    [41207]={i=109,o={{t=1,id=123918,n=40,s="tdb"}},c={4112,4446,0,25}},
    [41223]={i=119,o={{t=1,id=124103,n=40,s="tdb"}},c={4112,4446,0,25}},
    [41224]={i=109,o={{t=1,id=124103,n=40,s="tdb"}},c={4112,4446,0,25}},
    [41235]={i=124,o={{t=1,id=124113,n=40,s="tdb"}},c={4112,4446,0,25}},
    [41237]={i=109,o={{t=1,id=124113,n=40,s="tdb"}},c={4112,4446,0,25}},
    [41240]={i=130,o={{t=1,id=124109,n=40,s="tdb"}},c={4112,4446,0,25}},
    [41635]={i=116,o={{t=1,id=123892,n=1,s="tdb"}},c={4112,4446,0,25}},
    [41641]={i=117,o={{t=1,id=128899,n=1,s="tdb"}},c={4112,4446,0,25}},
    [41647]={i=121,o={{t=1,id=126987,n=1,s="tdb"}},c={4112,4446,0,25}},
    [41653]={i=125,o={{t=1,id=130227,n=1,s="tdb"}},c={4112,4446,0,25}},
    [41659]={i=118,o={{t=1,id=127839,n=5,s="tdb"}},c={4112,4446,0,25}},
    [41665]={i=126,o={{t=1,id=128987,n=1,s="tdb"}},c={4112,4446,0,25}},
    [41671]={i=123,o={{t=1,id=128545,n=1,s="tdb"}},c={4112,4446,0,25}},
    [41677]={i=122,o={{t=1,id=132514,n=1,s="tdb"}},c={4112,4446,0,25}},
    [43766]={i=109,o={{t=0,id=110004,n=1,s="tdb"}},c={4087,4521,636,25}},
  },
}
