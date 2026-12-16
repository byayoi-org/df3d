"""Ungulates. All dimensions in local sculpt coordinates, before fitting to DF tiles."""
import numpy as np
from sculpt import mix, rgb

SIDES = (-1, 1)


def hoof(m, x, z, r, split=False):
    for i in SIDES if split else [0]:
        w = r * (.405 if split else .82)
        p = z + .45*i*r
        m.stroke([(x+.21*r, 0, p, r, w), (x+.21*r, .30*r, p, r, w),
                  (x+.21*r, .81*r, p, r*.76, w*.84), (x+.21*r, 1.08*r, p, r*.48, w*.52)],
                 ("292322", "69584c"), .48, 12, 2, (1, 0, 0))


def locks(m, path, colors, count, width, end_spread):
    # Offset individual locks to break up the silhouette of the mane and tail.
    for i in range(count):
        a = i*2.4
        distance = np.sqrt(i/count)
        hair = []
        for j, (x, y, z, r) in enumerate(path):
            t = j/(len(path)-1)
            d = distance * (r+end_spread*t*t)
            hair.append((x+np.sin(a+t)*d, y+t*t*m.rng.uniform(-.042, .042),
                         z+np.cos(a+t)*d, max(.001, r*width)))
        m.stroke(hair, colors[i % len(colors)], .9, 6, 3)


def antler(m, s):
    bone = ("674536", "ead2a4")
    m.stroke([(1.015,1.90,s*.065,.047),(.89,2.08,s*.20,.035),
              (.63,2.22,s*.31,.030),(.64,2.40,s*.40,.018),(.74,2.54,s*.44,.002)], bone)
    for a,b,c in [
        ((.92,2.04,.17), (1.13,2.04,.21), (1.26,2.12,.22)),
        ((.85,2.10,.22), (.98,2.21,.28), (1.05,2.33,.29)),
        ((.69,2.17,.28), (.78,2.32,.31), (.92,2.43,.34)),
        ((.62,2.28,.35), (.54,2.42,.38), (.49,2.51,.41)),
        ((.64,2.39,.40), (.61,2.47,.44), (.62,2.58,.47))]:
        m.stroke([(x,y,z*s,r) for (x,y,z),r in zip([a,b,c], [.025,.015,.001])], bone, .62, 8)


def equine(m, kind):
    deer = kind in ("reindeer", "deer")
    long_ear = kind in ("donkey", "mule")
    unicorn = kind == "unicorn"
    base, light, dark, hair = {
        "horse": ("a15831","c67e49","392522","271c1a"),
        "unicorn": ("ede6d7","fffbf4","938990","c0b6af"),
        "donkey": ("887768","dfcfb1","423435","3d342e"),
        "mule": ("995d39","e3bf90","422f23","37251e"),
        "deer": ("aa6c41","f8e8c5","463327","4b3022"),
        "reindeer": ("776053","ece1cb","433328","554137")
    }[kind]
    thin = .82 if deer else 1
    m.mass((.03,1.13,0), (.695,.341*thin,.311*thin), -3)
    m.mass((-.56,1.19,0), (.403,.36*thin,.32*thin), 8, .11)
    m.mass((.48,1.15,0), (.34,.39*thin,.281*thin), 19, .13)
    m.mass((.67,1.42,0), (.485,.23*thin,.202*thin), 44, .13)
    m.mass((.901,1.667,0), (.325,.184*thin,.146*thin), 61, .096)
    m.mass((1.09,1.792,0), (.199,.161,.134*thin), -29, .058)
    m.mass((1.108,1.716,0), (.16,.137,.124*thin), -36, .045)
    m.mass((1.278,1.669,0), (.256,.111,.092*thin), -46, .045)
    m.mass((1.412,1.505,0), (.135,.098,.109*thin), -38, .038)
    m.mass((1.363,1.446,0), (.119,.069,.09*thin), -36, .013)
    for s in SIDES:
        z = s*.159*thin
        dx = .068*s
        m.mass((.474,1.129,z), (.307,.166*thin,.135*thin), -64, .069)
        m.mass((-.58,1.065,z), (.349,.216*thin,.171*thin), -56, .064)
        for leg in [[(.51,.998,.126), (.47,.83,.098), (.504+dx,.526,.071),
                     (.508+dx,.42,.052), (.48+dx*1.5,.187,.061), (.536+dx*1.6,.071,.051)],
                    [(-.611,1.103,.174), (-.487,.813,.125), (-.642,.684,.091),
                     (-.755-dx,.508,.072), (-.736-dx,.4,.052), (-.723-dx*1.6,.18,.062),
                     (-.672-dx*1.7,.071,.055)]]:
            m.limb([(x,y,z,r*thin) for x,y,r in leg], .026)
            hoof(m, leg[-1][0], z, .094*thin, deer)
        m.ear((1.039,1.884,s*.068),
              ((.862,2.24,s*.164) if long_ear else
               (.86,2.02,s*.298) if deer else (.988,2.108,s*.123)),
              .067 if long_ear else .056, base, "764641" if not unicorn else "cc9284", long_ear)
        m.eye((1.189,1.817,s*.112*thin), .024, "59331c", .39)
        m.oval((1.464,1.535,s*.078*thin), (.043,.018,.015), "322323", -51, .46)
        m.stroke([(1.509,1.424,0,.004),(1.475,1.431,s*.076*thin,.006),
                  (1.421,1.461,s*.105*thin,.005),(1.364,1.485,s*.097*thin,.001)], "3a2923", .48)
        if deer:
            antler(m,s)
    def coat(x,y,z):
        fur = mix(base, light, (.95-y)*2)
        if deer:
            fur = mix(fur, light, (x-.37)*3 * np.clip((1.77-y)*4,0,1))
        fur = mix(fur, dark, (.61-y)*4)
        fur = mix(fur, dark, (x-y+.29)*5)
        if long_ear or deer:
            fur = mix(fur, light, (x-y+.213)*10)
            fur = mix(fur, light, (.097-np.hypot(x-1.19,y-1.818))*15)
        if kind == "horse":
            fur = mix(fur, "ffeacc", np.minimum((.046-np.abs(z))*50,(x-1.08)*18))
            fur = mix(fur, "f6e3c4", (.20-y+z*.48)*50)
        return fur
    m.skin(coat, .016, 10800)
    if unicorn:
        m.stroke([(1.17,1.923,0,.056),(1.308,2.117,0,.035),(1.53,2.403,0,.0006)],
                 ("bd8742","fff3bc"), .37, 16, 10)
        spiral = []
        for i in range(85):
            t = i/84
            r = .055*(1-t)
            spiral.append((1.17+.36*t+.8*r*np.cos(i*.67),1.923+.48*t-.6*r*np.cos(i*.67),
                           r*np.sin(i*.67),.008*(1-t)+.0005))
        m.stroke(spiral, ("92582b","ffe8ac"), .39, 6, 1)
    if deer:
        m.oval((-.929,1.22,0),(.081,.16,.091),light,16)
        for i in range(12):
            z = m.rng.uniform(-.125,.125)
            m.stroke([(.944,1.54,z,.045),(.901,1.34,z,.039),(.81,1.16+m.rng.random()*.11,z,.002)],
                     (light,base), .87, 6)
        return
    colors = [hair, "f8efdc" if unicorn else "4e3627", "d5cec0" if unicorn else "34241d"]
    for i in range(30):
        t = i/29
        x = 1.01-.62*t
        y = 1.95-.424*t+.041*np.sin(5*t)
        length = (.11 if long_ear else .33 if unicorn else .225) * m.rng.uniform(.83,1.19)
        s = 1 if i%3 else -1
        m.stroke([(x,y-.078,0,.055), (x-.026,y+.04,.026*s,.044),
                  (x-.075,y+.009,.098*s,.039), (x-.155,y-length,.188*s,.002)],
                 colors[i%3], .92, 7)
    if not long_ear:
        for i in range(8):
            z = m.rng.uniform(-.062,.062)
            m.stroke([(1,1.905,z,.047),(1.132,1.983,z,.032),(1.255+m.rng.uniform(0,.064),1.862,z,.001)],
                     colors[i%3], .92, 6)
    if long_ear:
        m.stroke([(-.878,1.337,0,.05),(-1.06,.95,0,.024),(-1.08,.49,.07,.021)],base)
        locks(m,[(-1.079,.52,.066,.024),(-1.128,.36,.073,.05),(-1.18,.21,.11,.002)],colors,10,.63,.04)
    else:
        locks(m, [(-.829,1.377,0,.063),(-1.017,1.205,0,.076),(-1.085,.77,.059,.089),
                  (-1.207,.36,.10,.074),(-1.33,.169,.206,.002)],colors,22,.48,.106)


def livestock(m, kind):
    sheep, goat, pig = kind == "sheep", kind == "goat", kind in ("pig","boar")
    wool = sheep or kind == "alpaca"
    shaggy = kind == "yak"
    small = sheep or goat or kind in ("alpaca","llama")
    base = {"sheep":"eee1c7", "goat":"bf8e58", "pig":"e49c8a", "boar":"705344",
            "yak":"483631", "cow":"f4ead5", "buffalo":"594e4b", "alpaca":"cca477","llama":"9f6941"}[kind]
    h = .594 if pig else .79
    width = .276 if small else .338
    end = .57 if small else .64
    m.mass((0,h,0),(.774,.32 if small else .383,width))
    m.mass((-.521,h+.037,0),(.355,.36,width*.95),16,.12)
    m.mass((.484,h+.044,0),(.343,.37,width*.95),-14,.11)
    if shaggy:
        m.mass((.255,1.061,0),(.584,.32,.304),5,.1)
    for s in SIDES:
        z = width*s*.543
        for f in SIDES:
            x = f*.537
            dx = .062*f*s
            m.mass((x,h-.078,z),(.202,.307,width*.52),-21 if f<0 else 12,.062)
            knee = x+(-.136 if f<0 else -.022)
            m.limb([(x,h-.135,z,.135),(x+.062,h-.26,z,.1),
                    (knee+dx,.348 if not pig else .224,z,.065),
                    (x+dx-.051,.153,z,.049),(x+dx,.069,z,.052)],.024)
            hoof(m,x+dx,z,.081,True)
        if pig:
            m.ear((.825,.704,.103*s),(.882,.951,.23*s),.105,base,"8f4a43")
            m.eye((.966,.628,.169*s),.025,"66361d",.38)
            m.oval((1.276,.513,.053*s),(.006,.032,.019),"67322b",11)
            m.stroke([(1.24,.422,0,.004),(1.187,.419,.083*s,.008),(1.063,.451,.114*s,.002)],"73362c")
            if kind == "boar":
                m.stroke([(1.13,.419,.07*s,.029),(1.17,.451,.135*s,.023),(1.158,.55,.165*s,.002)],"fff0cb")
    if pig:
        m.mass((.79,.59,0),(.304,.223,.214),-6,.121)
        m.mass((1.009,.552,0),(.236,.142,.137),-17,.052)
        m.mass((1.112,.503,0),(.152,.089,.111),3,.032)
        m.stroke([(1.175,.499,0,.083,.095),(1.234,.505,0,.099,.119),
                  (1.269,.508,0,.085,.108),(1.276,.509,0,.04,.082)],
                 ("ab5d50","f59583") if kind == "pig" else ("452e25","7f5643"),.55,20)
        m.stroke([(-.806,.744,0,.022),(-.976,.812,0,.018),(-1,.742,.013,.016),
                  (-.915,.735,.024,.014),(-.966,.815,.035,.011),(-1.04,.775,.044,.003)],base)
        m.skin(lambda x,y,z: mix(base,"603629" if kind=="boar" else "b26558",
                                 np.maximum((x-1)*3,(.3-y)*4)),.012,7900,.71)
        return
    if small:
        chin = 1.83 if kind=="llama" else 1.64 if kind == "alpaca" else 1.188
        m.limb([(.50,.876,0,.23),(.716,chin-.10,0,.142),(.81,chin,0,.12)],.084)
        m.mass((.856,chin,0),(.204,.158,.146),-28,.05)
        m.mass((1.012,chin-.104,0),(.182,.104,.093),-38,.028)
        m.oval((1.122,chin-.17,0),(.056,.048,.069),"46332b",-35,.50)
        for s in SIDES:
            m.eye((.941,chin+.006,.121*s),.026,"c39051",.52)
            m.ear((.809,chin+.067,.093*s),
                  (.816 if kind=="llama" else .714,chin+(.361 if kind=="llama" else .255 if not sheep else .018),.264*s),.062,base,"925d4c",True)
            if goat:
                m.stroke([(.80,chin+.079,.078*s,.051),(.753,1.472,s*.165,.039),
                          (.57,1.62,s*.219,.026),(.395,1.653,s*.25,.002)],("98785e","392923"))
        if goat:
            locks(m,[(1.028,1.014,0,.041),(1.022,.915,0,.043),(.947,.77,0,.002)],
                  ["543b2e","674936"],9,.59,.029)
        m.oval((-.852,.933,0),(.153,.055,.065),base,68 if sheep else -39)
    else:
        m.mass((.726,.91,0),(.413,.26,.226),19,.1)
        m.mass((1.013,.957,0),(.249,.199,.18),-54,.087)
        m.mass((1.143,.788,0),(.211,.135,.134),-51,.035)
        m.oval((1.239,.706,0),(.124,.091,.15),"cf907d" if kind=="cow" else "332828",-30,.56)
        for s in SIDES:
            m.eye((1.115,.982,s*.147),.032,"744221",.57)
            m.oval((1.307,.718,.087*s),(.023,.013,.022),"382021",42,.38)
            m.ear((.948,1.029,.118*s),(.814,1.056,.39*s),.091,base,"994f48",True)
            span = .72 if kind=="buffalo" else .53 if shaggy else .36
            m.stroke([(.957,1.096,.105*s,.064),(.904,1.158,span*.7*s,.048),
                      (.945,1.235,span*s,.032),(1.084,1.49 if shaggy else 1.368,span*.91*s,.002)],
                     ("ddc697","493428"),.55,12)
        m.stroke([(-.749,1.012,0,.051),(-.925,.88,0,.032),(-.951,.397,.083,.018)],base)
        locks(m,[(-.95,.409,.078,.025),(-.967,.323,.103,.047),(-1.021,.169,.182,.002)],
              ["392c25","4a3d31"],10,.5,.04)
        if shaggy:
            for s in SIDES:
                for i in range(40):
                    x = m.rng.uniform(-.698,.77)
                    d = (.31-.09*abs(x))*s
                    m.stroke([(x,.855,d*.8,.073),(x-.03,.63,d*1.06,.074),
                              (x-.093,m.rng.uniform(.20,.44),d*1.16,.002)],
                             (base,"77513a" if i%2 else "362824"),.94,6)
    def hide(x,y,z):
        c = mix(base,"524037",(.425-y)*7)
        if kind=="cow":
            patches = np.sin(7*x-1.6*y)+.58*np.sin(10*y+3*z)+.19*np.cos(22*x+9*y+8*z)
            c = mix(base,"332825",np.minimum((patches-.035)*5,(y-.41)*8))
            c = mix(c,"f6f1df",np.minimum((x-.851)*12,(.07-abs(z))*29))
        if small:
            c = mix(c,"594237" if sheep else "785039",(x-.876)*9)
            c = mix(c,"fef5da",np.minimum((x-.865)*12,(.038-abs(z))*33))
        return c
    def fleece(x,y,z):
        return (.012*np.sin(46*x+np.sin(y*31))*np.cos(y*48+z*7)*np.sin(z*45+x*5)
                +.007*np.cos(z*61+y*69)*np.sin(58*x-y*11))*np.clip((.881-x)*9,0,1)*np.clip((y-.37)*12,0,1)
    m.skin(hide,.011 if wool else .015,13900 if wool else 9100,.91 if wool else .8,fleece if wool else None)

