-- aa/data/world_quests/wq_2112.lua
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
  mapId = 2112,
  q = {
    [72783]={i=0,o={{t=3,id=185542,n=1,s="tdb",c={37,-699,797,25}}},c={83.5,-1068,869.5,369}},
    [76361]={i=0,o={{t=0,id=199261,n=1,s="wh"}},c={131,-820,822.5,179}},
    [78643]={i=0,o={{t=0,id=213198,n=1,s="tdb",c={312,-1044,1436,25}}},c={312,-1044,1436,25}},
    [79321]={i=0,o={{t=0,id=199336,n=1,s="wh"}},c={80,-898,837,25}},
    [80385]={i=0,o={{t=0,id=196607,n=1,s="tdb"},{t=0,id=198739,n=1,s="tdb"},{t=0,id=198740,n=1,s="tdb"}},c={104,-927,837,25}},
    [81993]={i=0,o={{t=1,id=220737,n=50,s="tdb"}},c={-263,-747,694,25}},
    [81994]={i=0,o={{t=1,id=220737,n=500,s="tdb"}},c={-263,-747,694,25}},
    [82672]={i=0,o={{t=0,id=224334,n=1,s="wh"}},c={61,-975,836,25}},
  },
}
