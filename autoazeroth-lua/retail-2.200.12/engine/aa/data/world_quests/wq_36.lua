-- aa/data/world_quests/wq_36.lua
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
  mapId = 36,
  q = {
    [11739]={i=0,o={{t=2,id=187922,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-8250,-2626,133,25}},
    [11768]={i=0,o={{t=2,id=187956,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-7596,-2087,125,25}},
    [11810]={i=0,o={{t=0,id=25892,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-8259,-2619,133,25}},
    [11844]={i=0,o={{t=0,id=25927,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-7599,-2076,127,25}},
    [86822]={i=0,o={{t=0,id=240747,n=1,s="wh"},{t=0,id=246899,n=1,s="wh"},{t=0,id=246863,n=1,s="wh",c={-8000,-1517,134,25}}},c={-8003,-1518,134.5,25}},
    [86823]={i=0,o={{t=0,id=7025,n=1,s="wh",c={-8119,-1661,140,263}},{t=0,id=48118,n=1,s="wh"},{t=0,id=48121,n=1,s="wh"},{t=0,id=248159,n=1,s="wh"}},c={-8113,-1661,140,263}},
    [86824]={i=0,o={{t=0,id=241635,n=2,s="wh"}},c={-8078,-1659.5,133.5,296.5}},
    [86825]={i=0,o={{t=0,id=245718,n=1,s="wh",c={-8136,-1626.5,137,251.5}},{t=1,id=246704,n=1,s="wh"}},c={-8118.5,-1626.5,136,251.5}},
    [86826]={i=0,o={{t=0,id=245719,n=1,s="wh",c={-7654.5,-1171,240,72.5}},{t=1,id=246699,n=1,s="wh",c={-7654.5,-1171,240,72.5}}},c={-7701.5,-1171,226.5,119.5}},
    [86827]={i=0,o={{t=0,id=248116,n=1,s="wh"},{t=1,id=247218,n=8,s="wh"}},c={-7821,-1131,213,25}},
    [86828]={i=0,o={{t=0,id=237268,n=1,s="wh",c={-7821,-1131,213,25}}},c={-7798,-1295.5,179.5,164.5}},
    [86829]={i=0,o={{t=0,id=248191,n=1,s="wh"}},c={-7916,-1542.5,140,141}},
    [86830]={i=0,o={{t=0,id=48201,n=3,s="wh",c={-7749,-1617.5,136,147.5}},{t=0,id=237507,n=1,s="wh",c={-7743,-1524,136,54}}},c={-7749,-1612.5,138.5,152.5}},
    [86831]={i=0,o={{t=0,id=242343,n=1,s="wh",c={-7700,-1444,140,25}},{t=1,id=235625,n=1,s="wh",c={-7700,-1444,140,25}},{t=0,id=237507,n=1,s="wh"}},c={-7737.5,-1452,143,37.5}},
    [86832]={i=0,o={{t=0,id=248252,n=1,s="wh"},{t=0,id=253041,n=1,s="wh",c={-8054,-1623,134,25}},{t=0,id=253057,n=1,s="wh"}},c={-8056,-1622.5,133.5,25}},
    [91391]={i=0,o={{t=0,id=247004,n=1,s="wh"}},c={-7914,-1326.5,174,195.5}},
    [91726]={i=0,o={{t=0,id=248269,n=1,s="wh",c={-8058,-1624,133,25}},{t=0,id=250238,n=1,s="wh",c={-8058,-1622,133,25}}},c={-8058,-1623,133,25}},
  },
}
