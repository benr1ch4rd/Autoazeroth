-- aa/data/world_quests/wq_1462.lua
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
  mapId = 1462,
  q = {
    [54965]={i=0,o={{t=0,id=150425,n=12,s="tdb"},{t=0,id=156166,n=1,s="tdb"}},c={3069,5145,21,25}},
    [55695]={i=0,o={{t=1,id=168246,n=8,s="tdb"}},c={3012,5140,25,25}},
    [55813]={i=0,o={{t=0,id=153269,n=12,s="tdb"}},c={2483,5169,130,25}},
    [55994]={i=0,o={{t=1,id=168608,n=12,s="tdb"}},c={3190,5234,23,25}},
    [56082]={i=0,o={{t=0,id=153523,n=15,s="tdb"}},c={3060,4800,1,25}},
    [56083]={i=0,o={{t=0,id=153523,n=15,s="tdb"}},c={3276,4896,4,25}},
    [56131]={i=109,o={{t=0,id=154198,n=3,s="tdb"}},c={3130,5008,23,25}},
    [56139]={i=109,o={{t=0,id=154252,n=6,s="tdb"}},c={3134,5010,0,25}},
    [56141]={i=109,o={{t=0,id=154198,n=3,s="tdb"}},c={3134,5010,0,25}},
    [56326]={i=0,o={{t=0,id=153271,n=8,s="tdb"}},c={2483,5172,130,25}},
    [56327]={i=0,o={{t=0,id=150425,n=12,s="tdb"},{t=0,id=156166,n=1,s="tdb"}},c={3069,5145,21,25}},
    [56328]={i=0,o={{t=1,id=168608,n=12,s="tdb"}},c={3190,5224,23,25}},
    [56334]={i=0,o={{t=0,id=154608,n=1,s="tdb"}},c={2596,5220,87,25}},
    [56373]={i=0,o={{t=0,id=154816,n=1,s="tdb"},{t=1,id=169391,n=3,s="tdb"}},c={2946,5755,7,25}},
    [56380]={i=0,o={{t=0,id=149850,n=1,s="tdb"}},c={3223,5620,29,25}},
    [56434]={i=1,o={{t=0,id=150393,n=1,s="tdb"},{t=0,id=150389,n=1,s="tdb"}},c={3131,5046,21,25}},
    [56532]={i=0,o={{t=0,id=155339,n=1,s="tdb"},{t=0,id=152992,n=40,s="tdb"},{t=0,id=155341,n=5,s="tdb"},{t=0,id=155343,n=8,s="tdb"}},c={3387,4731,22,25}},
    [57326]={i=0,o={{t=1,id=171248,n=150,s="tdb"}},c={3107,4887,0,25}},
    [57327]={i=0,o={{t=1,id=171248,n=150,s="tdb"}},c={3104,4891,0,25}},
  },
}
