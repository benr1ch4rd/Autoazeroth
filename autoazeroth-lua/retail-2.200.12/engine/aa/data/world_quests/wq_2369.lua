-- aa/data/world_quests/wq_2369.lua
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
  mapId = 2369,
  q = {
    [83827]={i=0,o={{t=0,id=227717,n=1,s="tdb",c={1757,588,0,25}},{t=0,id=227760,n=7,s="tdb",c={1759,530,0,120}}},c={1761,524.5,2.5,125.5}},
    [84001]={i=0,o={{t=0,id=227993,n=2,s="tdb"},{t=0,id=228041,n=5,s="tdb"},{t=1,id=226853,n=12,s="tdb",c={1893.5,254,12.5,77}},{t=0,id=227991,n=1,s="tdb",c={1914,290,34,25}},{t=0,id=227992,n=1,s="tdb",c={1876,199,23,25}},{t=2,id=456290,n=2,s="tdb",c={1917.5,308,35.5,25}},{t=2,id=456482,n=3,s="tdb",c={1889,234.5,0,25}}},c={1912.5,263,18,86}},
    [84225]={i=0,o={{t=0,id=232080,n=12,s="tdb",c={1858,139,-4.5,155}},{t=0,id=231811,n=12,s="tdb",c={1858.5,138.5,-6.5,154.5}},{t=0,id=233773,n=1,s="tdb"}},c={1858,139,-6,155}},
    [84241]={i=0,o={{t=0,id=232303,n=15,s="tdb",c={2290,470,-4.5,84}},{t=0,id=232368,n=1,s="tdb"},{t=0,id=233749,n=1,s="tdb",c={2364,321,-42,25}}},c={2290,420,-20.5,99}},
    [84248]={i=0,o={{t=0,id=233095,n=5,s="tdb",c={2120,286,38,39}},{t=0,id=233137,n=1,s="tdb",c={2127,283,50,25}}},c={2089,286,44,66}},
    [84252]={i=0,o={{t=2,id=475252,n=6,s="tdb"},{t=2,id=475290,n=6,s="tdb"},{t=2,id=475292,n=6,s="tdb"},{t=0,id=232210,n=6,s="tdb"},{t=0,id=232272,n=1,s="tdb"}},c={2021,240,30,208}},
    [84680]={i=0,o={{t=0,id=230180,n=8,s="tdb",c={1806.5,268.5,0,284.5}},{t=0,id=229973,n=8,s="tdb",c={1805,268.5,-0.5,283.5}},{t=0,id=230263,n=1,s="tdb",c={1760,494,-1,25}}},c={1826.5,268.5,0.5,284.5}},
    [85653]={i=0,o={{t=1,id=232860,n=1,s="tdb"},{t=1,id=232861,n=1,s="tdb"},{t=1,id=232862,n=1,s="tdb"}},c={2077.5,-18.5,2,25}},
    [85655]={i=0,o={{t=0,id=233968,n=10,s="tdb"}},c={2066.5,-2,2,25}},
    [85656]={i=0,o={{t=1,id=232860,n=1,s="tdb"},{t=1,id=232862,n=1,s="tdb"},{t=1,id=232861,n=1,s="tdb"}},c={2091,-10.5,2,25}},
    [85657]={i=0,o={{t=0,id=234501,n=1,s="tdb"}},c={2047,-4,3,25}},
  },
}
