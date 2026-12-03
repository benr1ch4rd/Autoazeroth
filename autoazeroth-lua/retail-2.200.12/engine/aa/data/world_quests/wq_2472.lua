-- aa/data/world_quests/wq_2472.lua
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
  mapId = 2472,
  q = {
    [87001]={i=0,o={{t=1,id=235866,n=1,s="tdb"},{t=1,id=235913,n=1,s="tdb"},{t=1,id=235982,n=1,s="tdb"}},c={-1223,-245,514,25}},
    [87343]={i=0,o={{t=1,id=235917,n=1,s="tdb"},{t=1,id=236688,n=1,s="tdb"},{t=1,id=237354,n=1,s="tdb"}},c={-1218,-244,513,25}},
    [87344]={i=0,o={{t=0,id=239812,n=1,s="tdb"}},c={-1213,-247,513,25}},
    [87546]={i=0,o={{t=1,id=236964,n=1,s="tdb"},{t=1,id=236937,n=1,s="tdb"},{t=1,id=239249,n=1,s="tdb"}},c={-1219,-245,514,25}},
    [89490]={i=0,o={{t=1,id=239607,n=1,s="tdb"},{t=1,id=239484,n=1,s="tdb"},{t=1,id=239564,n=1,s="tdb"}},c={-1226,-243,514,25}},
    [90663]={i=0,o={{t=0,id=243291,n=1,s="tdb",c={-958,-216,532,25}},{t=0,id=243301,n=1,s="tdb",c={-954,-215,534,25}},{t=1,id=242535,n=10,s="tdb"},{t=0,id=243718,n=1,s="tdb",c={-947,-209,532,25}}},c={-1082,-310.5,523.5,135}},
    [90729]={i=0,o={{t=0,id=243741,n=6,s="tdb"},{t=1,id=242667,n=1,s="tdb"},{t=0,id=243769,n=1,s="tdb"},{t=0,id=244232,n=1,s="tdb"},{t=1,id=242708,n=1,s="tdb"},{t=0,id=243781,n=1,s="tdb"},{t=0,id=235643,n=1,s="tdb"},{t=0,id=243793,n=1,s="tdb"},{t=0,id=243747,n=1,s="tdb"},{t=0,id=243743,n=1,s="tdb"},{t=0,id=243752,n=1,s="tdb"},{t=0,id=243764,n=1,s="tdb"},{t=0,id=244220,n=1,s="tdb"}},c={-1217,-412,513,25}},
    [90747]={i=0,o={{t=0,id=243924,n=1,s="tdb"},{t=0,id=243927,n=1,s="tdb"}},c={-958,-216,532,25}},
    [90769]={i=0,o={{t=0,id=243915,n=1,s="wh"},{t=0,id=236265,n=1,s="wh"},{t=1,id=242733,n=1,s="wh"}},c={-1015,-250,532,25}},
    [90770]={i=0,o={{t=0,id=238335,n=1,s="tdb"},{t=1,id=243049,n=10,s="tdb"},{t=1,id=243050,n=3,s="tdb"},{t=1,id=243053,n=1,s="tdb"},{t=1,id=243055,n=1,s="tdb"},{t=1,id=243054,n=1,s="tdb"}},c={-1015,-250,532,25}},
    [90773]={i=0,o={{t=1,id=242794,n=12,s="tdb"},{t=1,id=242796,n=5,s="tdb"},{t=1,id=242797,n=5,s="tdb"}},c={-1015,-242,532,25}},
  },
}
