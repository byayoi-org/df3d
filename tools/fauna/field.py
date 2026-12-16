"""Small wildlife sculpted around the hinge lines of the wings and legs."""
import numpy as np
from sculpt import mix

SIDES = (-1, 1)


def insect(m, kind):
    hard = kind in ("beetle","firefly","roach")
    long_body = kind in ("dragonfly","damselfly","mosquito","mantis","grasshopper")
    scale_wings = kind in ("butterfly","moth")
    bee = kind in ("bee","bumblebee")
    abdomen,thorax,foot = {
        "butterfly": ("342737","4b3435","201e2b"), "moth": ("b89a70","b68567","57463c"),
        "ant": ("421d16","823521","5c261b"), "termite": ("e1ca98","aa6844","846031"),
        "beetle": ("155644","274137","231f29"), "firefly": ("302835","9e4326","2b221e"),
        "bee": ("cf8c31","b48038","482e1d"), "bumblebee": ("2e2620","d0a037","302023"),
        "dragonfly": ("207987","396d6c","211c20"), "damselfly": ("196d9f","26859b","211d24"),
        "fly": ("2e3a3b","485552","36323b"), "mosquito": ("4a3438","755948","382e2c"),
        "grasshopper": ("9d9d36","738535","79602a"), "mantis": ("84a351","63813c","698544"),
        "roach": ("6f3925","61312c","8e4f31")
    }[kind]
    head = .402 if kind=="mantis" else .263
    h = .245 if kind=="mantis" else .153
    height = .364 if kind=="mantis" else h
    thickness = .048 if long_body or scale_wings else .163 if hard or bee else .098
    end = -1.03 if long_body else -.624 if scale_wings else -.457
    m.oval((0,h,0),(.159,.123,.123),thorax,finish=.48)
    m.oval((head,height,0),(.114,.096,.135 if kind=="mantis" else .11),thorax,finish=.46)
    m.stroke([(.036,h,0,.072),(head*.56,(height+h)*.5,0,.05),(head,height,0,.053)],thorax)
    for j in range(8):
        t = (j+.5)/8
        r = thickness*(.48+.52*np.sin(t*np.pi))
        color = "332422" if bee and j%2 else ("ffe7a1" if kind=="bumblebee" and j==7 else abdomen)
        x = -.103+(end+.103)*t
        m.oval((x,h+.037*np.sin(t*np.pi),0),((.071-end)/10,r*.88,r),color,finish=.46)
    for s in SIDES:
        m.oval((head+.037,height+.027,s*.085),(.066,.072,.061),"672f2a" if kind=="fly" else "1b1c20",finish=.18)
        m.oval((head+.079,height+.062,s*.112),.012,"b4e7d4",finish=.23)
        for j in range(3):
            x = .12-j*.116
            if j==0 and kind=="mantis":
                m.stroke([(.184,.293,.049*s,.041),(.32,.147,.117*s,.026),(.514,.315,.12*s,.041),
                          (.447,.206,.12*s,.016),(.434,.172,.12*s,.002)],thorax)
                for k in range(6):
                    m.stroke([(.49-.014*k,.29-.011*k,.12*s,.007),(.516-.014*k,.29-.011*k,.12*s,.001)],foot)
                continue
            knee = .489 if j==2 and kind=="grasshopper" else h+.036
            m.stroke([(x,h,.047*s,.024),(x*1.95,knee,.189*s,.037 if knee>.4 else .018),
                      (x*2.07,.025,s*.281,.011),(x*2.56,.006,s*.324,.003)],(thorax,foot),.53,7,3)
        if kind not in ("fly","dragonfly","damselfly"):
            m.stroke([(head+.05,height+.052,s*.032,.009),(head+.177,height+.186,s*.108,.006),
                      (head+.344,height+.203,s*.159,.012 if scale_wings else .002)],foot)
        if kind in ("ant","termite"):
            m.stroke([(.326,h-.031,.042*s,.025),(.407,h-.08,.052*s,.021),(.427,h-.061,.01*s,.003)],foot)
            continue
        if hard:
            m.oval((-.245,h+.096,.071*s),(.231,.089,.112),abdomen,8,.34,18,10)
            for j in range(3):
                m.stroke([(-.059,h+.139,s*(.023+j*.029),.004),(-.239,h+.187,s*(.013+j*.04),.005),
                          (-.42,h+.122,s*(.021+j*.027),.002)],"896540" if kind=="roach" else "3b9270")
            if kind=="firefly":
                m.oval((-.426,h-.017,.025*s),(.081,.06,.054),"d4cf6a")
            continue
        if kind in ("mantis","grasshopper"):
            m.stroke([(.092,h+.071,s*.059,.061,.02),(-.395,h+.062,s*.112,.093,.022),
                      (-1.014,h+.015,s*.024,.011,.009)],("557831","b0b369"),.53,12,5,(0,1,0))
            continue
        for j in range(1 if kind in ("fly","mosquito") else 2):
            a = .22 if not j else -.33
            span = .92 if scale_wings else .99 if long_body else .65
            y = .443 if scale_wings else .274
            r = .327 if scale_wings else .049 if kind=="damselfly" else .089
            if bee or kind in ("fly","mosquito","moth"):
                a -= .59
                span *= .63
            color = "e37b33" if kind=="butterfly" else "ad8062" if kind=="moth" else "b5ceca"
            m.stroke([(.092-.146*j,h+.061,s*.079,.041,.013),(a*.57,y*.88,span*.49*s,r*.75,.014),
                      (a,y,span*.84*s,r,.012),(a*.97,y+.034,span*s,.017,.003)],(color,"423032" if scale_wings else "758784"),.53,18,5,(1,0,0))
            for k in range(-2,3):
                m.stroke([(.092-.146*j,h+.074,s*.079,.006),(a*.57+r*k*.245,y*.88+.013,span*.49*s,.004),
                          (a+r*k*.39,y+.012,span*.84*s,.002)],foot)
                if scale_wings:
                    m.oval((a+r*k*.324,y+.026,s*span*.86),(.025,.012,.03),"fff1c5",finish=.88)
    if kind=="mosquito":
        m.stroke([(.31,h,0,.012),(.629,.025,0,.003)],foot)


def ape(m, kind):
    gorilla = kind=="gorilla"
    coat = {"gorilla":"343238","chimp":"422f2a","orangutan":"973c16","gibbon":"693d28"}[kind]
    reach = .311 if gorilla else .424 if kind=="orangutan" else .345
    m.mass((-.16,.48,0),(.282,.242,.205),33)
    m.mass((.062,.673,0),(.285,.293,.36 if gorilla else .26),34)
    m.mass((.217,.915,0),(.192,.228,.19),-7)
    m.mass((.379,.849,0),(.15,.094,.143),-9)
    for s in SIDES:
        m.mass((.326,.961,.079*s),(.115,.053,.089),-14)
        m.oval((.369,.922,.084*s),(.051,.051,.055),"372d2d")
        m.eye((.402,.927,.086*s),.024,"a46334",.91)
        m.oval((.471,.875,.039*s),(.043,.033,.051),"463432")
        m.oval((.509,.884,.035*s),(.016,.011,.015),"171719")
        m.oval((.161,.907,.183*s),(.059,.068,.032),"70534b")
        z = s*.168
        m.limb([(-.257,.473,z,.138),(-.128,.241,z,.114),(-.298,.099,z,.066),(-.163,.042,z,.042)])
        z = s*reach
        thick = .136 if gorilla else .091
        m.limb([(.093,.738,z*.74,thick*1.19),(-.012,.441,z,thick),(.249,.137,z,thick*.64),(.272,.06,z,.068)])
        for j in range(-2,3):
            m.stroke([(.254,.104,z+j*.024,.022),(.33,.045,z+j*.026,.019),(.307,.018,z+j*.026,.011)],"473638")
            m.oval((-.104,.031,s*.168+j*.024),(.067,.024,.018),"5f4640")
        if kind=="orangutan":
            m.oval((.297,.889,.151*s),(.081,.175,.132),"744034",8)
            for j in range(16):
                z = s*(reach*.77+.09*np.sin(j*.26))
                m.stroke([(.132-.013*j,.743,z,.031),(.109-.013*j,.523,z*1.17,.026),
                          (.04-.013*j,.353,z*1.24,.002)],(coat,"b75e29"))
    m.skin(lambda x,y,z:mix(mix(coat,"86848a",np.clip((.02-x)*5,0,1)*int(gorilla)),"694c45",
                            np.minimum((x-.316)*15,(y-.702)*12)),.011,9200,.72)


def gills(m, kind):
    pale = kind=="olm"
    head = .271
    m.mass((0,.136,0),(.393,.091,.116))
    m.mass((head,.16,0),(.191,.079,.096 if pale else .161))
    m.limb([(-.241,.131,0,.09),(-.741,.121,.066,.061),(-1.049,.153,.26,.018)])
    m.oval((-.632,.134,.064),(.416,.119,.018),"ecc2ab")
    for s in SIDES:
        if not pale:
            m.eye((.37,.192,s*.112),.02,"663439")
        for i in range(3):
            x=.247-.055*i
            z=(.197+.036*i)*s
            m.stroke([(x,.184,.087*s,.018),(x-.055,.245,z,.012),(x-.09,.339,z,.003)],"cc6867")
            for j in range(8):
                for sign in SIDES:
                    m.stroke([(x-.05-.005*j,.244+.012*j,z,.006),(x-.042-.005*j,.272+.01*j,z+sign*.039,.001)],"bc4757")
        for f in SIDES:
            x=.19*f
            m.limb([(x,.119,.074*s,.043),(x-.061,.074,.167*s,.026),(x+.038,.021,.201*s,.018)])
            for j in range(3 if pale else 4+int(f<0)):
                m.stroke([(x+.033,.024,.198*s,.009),(x+.072,.011,.173*s+j*.015*s,.003)],"e29c8c")
    m.skin(lambda x,y,z:mix("f9dfbb","daa083",(y-.14)*5),.007,5700,.42)
