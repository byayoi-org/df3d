"""Birds with layered flight feathers, bills, crests and webbed or grasping feet."""
import numpy as np
from sculpt import mix
from herd import SIDES


def bird(m, kind):
    down, flight, tip, head, bill, height = {
        "owl": ("c8a575","745238","604731","a5825b","523a30",.705),
        "vulture": ("392d25","291d1a","3b2923","c58379","d1b375",.831),
        "parrot": ("43ae47","135ea4","2a465b","579f49","dbb276",.729),
        "kakapo": ("8e9a3f","65753e","574a25","b7bf53","848979",.628),
        "hornbill": ("18242b","312b2d","fffeee","f0c370","eb8533",.78),
        "puffin": ("e9e4da","2d3236","343437","eee2d5","ed5e2f",.706),
        "loon": ("ebeee9","252e37","313334","1f323a","575254",.776),
        "albatross": ("f3efe7","353031","312f30","fcfbf5","e4bd8a",.724),
        "stork": ("fbf5e8","e8e4df","252126","faf6ef","bd4936",1.29),
        "kiwi": ("7d6041","8e7452","ac8563","967857","dcbb80",.48),
        "peafowl": ("1f736f","273956","37577f","1766a1","a5a39a",1.01),
        "guineafowl": ("6c6664","434048","333238","99b6be","dbb879",.83),
        "beak_dog": ("6c4d37","6e5f44","5e462e","ac703c","b8926a",.867),
        "elk_bird": ("997053","775739","e4ccad","573825","715138",1.196),
        "dodo": ("a69c87","725e51","f4e4c5","63616b","d5af52",.76),
        "goose": ("f8f2e4","dfdbcc","f1ede2","fcf4df","ed7a1b",1.06),
        "duck": ("c9c6b7","6e736a","313842","145548","e6ae26",.676),
        "swan": ("faf1e5","eee7d9","fff9f2","fdfdf8","df6220",1.24),
        "chicken": ("ac5629","8e421f","28353a","d78b3b","ddb33c",.84),
        "turkey": ("4f3b33","624635","2e201f","7293a0","c59a64",.91),
        "raven": ("272632","2e3441","1c1d26","292a39","28252a",.681),
        "eagle": ("583c2d","624536","36281b","efebdc","f3a625",.713),
        "songbird": ("c88c48","806441","403027","694330","453529",.69),
        "ostrich": ("413c36","4d4844","dfd9ca","ad9278","986c5c",1.32)
    }[kind]
    water = kind in ("duck","goose","swan","albatross","puffin","loon")
    fowl = kind in ("chicken","turkey")
    turkey = kind == "turkey"
    foot = bill if water or kind in ("chicken","eagle") else "845943" if turkey else "483a34"
    lift = .54 if kind=="stork" else .35 if kind in ("ostrich","elk_bird","beak_dog") else 0
    h = .358+lift
    height += lift
    r = .154 if kind in ("dodo","beak_dog") else .116 if fowl else .127
    m.mass((0,h,0),(.449,.216 if water else .295 if kind in ("kiwi","dodo") else .244,.215),-9 if water else 8)
    m.mass((.216,h+.044,0),(.22,.203,.187),20,.075)
    m.mass((-.32,h+.062,0),(.176,.104,.131),-14,.048)
    if kind in ("owl","kakapo"):
        m.mass((.293,height-.029,0),(.24,.207,.208))
        m.mass((.163,h+.134,0),(.302,.245,.243))
    if height-h > .56:
        m.limb([(.273,h+.093,0,.142),(.361,h+.259,0,.089),(.311,height-.216,0,.067),
                (.332,height-.086,0,.066),(.386,height,0,.079)], .045)
    else:
        m.mass((.324,h+(height-h)*.55,0),((height-h)*.56,.124,.132),64,.062)
    m.mass((.411,height,0),(.154,r,.115),-5,.039)
    def plumage(x,y,z):
        c = mix(down,head,np.minimum((x-.125)*9,(y-h-.125)*10))
        if kind=="duck":
            c = mix(c,"834329",np.minimum((x-.173)*16,(.562-y)*58))
            c = mix(c,"fff3e4",np.minimum((.02-abs(y-.552))*70,(x-.201)*14))
            c = mix(c,head,(y-.566)*82)
        if turkey:
            c = mix(c,"b53429",np.minimum((y-.522)*10,(.878-y)*11))
        if kind=="songbird":
            c = mix(c,"ebd9b8",(.399-y)*8)
        return c
    m.skin(plumage,.009,6000)
    length = .228 if water else .182 if not fowl else .138
    if kind=="kiwi":
        length = .382
    length = {"stork":.519,"hornbill":.423,"loon":.28,"albatross":.328,"owl":.103}.get(kind,length)
    end = .514+length
    if kind in ("dodo","beak_dog"):
        m.stroke([(.487,height-.021,0,.113,.103),(.652,height+.039,0,.096,.089),
                  (.78,height-.029,0,.085,.062),(.807,height-.173,0,.004,.006)],("5f5242",bill),.49,16,5,(0,1,0))
    if kind=="guineafowl":
        m.oval((.375,height+.137,0),(.046,.081,.036),"895939",-32)
        for s in SIDES:
            m.oval((.466,height-.068,s*.093),(.059,.054,.021),"bb372d")
    if kind=="elk_bird":
        for s in SIDES:
            for i in range(4):
                m.stroke([(.34,height+.092,s*.056,.025),(.229,height+.19,s*.219,.021),
                          (.122-i*.083,height+.233+i*.037,s*(.25+i*.06),.017),
                          (.14-i*.08,height+.414+i*.028,s*(.28+i*.061),.001)],"c7ab8a")

    if kind in ("parrot","kakapo","owl","vulture","eagle"):
        scale = .67 if kind=="owl" else 1.
        m.stroke([(.483,height-.019,0,.073,.066),(.581,height+.019,0,.061,.054),
                  (.629,height-.061,0,.045,.032),(.602,height-.151*scale,0,.004,.006)],bill,.43,14,5,(0,1,0))
        m.oval((.543,height-.077,0),(.061,.042,.049),"584237",-.7)
    elif kind=="puffin":
        m.stroke([(.476,height-.041,0,.111,.058),(.596,height-.033,0,.114,.048),
                  (.715,height-.091,0,.037,.019),(.724,height-.106,0,.002,.003)],("fba631",bill),.42,18,5,(0,1,0))
        for j in range(3):
            m.oval((.537+.037*j,height-.037,0),(.031,.124-.013*j,.063-.006*j),
                   ["46545c","fcda71","e85a27"][j],13)
    elif kind=="hornbill":
        m.stroke([(.493,height-.037,0,.104,.091),(.704,height+.039,0,.094,.078),
                  (.921,height-.079,0,.056,.034),(1.01,height-.206,0,.003,.003)],(bill,"713324"),.46,18,6,(0,1,0))
        m.oval((.669,height+.105,0),(.212,.092,.059),"d4ac4f",13)
    elif kind not in ("dodo","beak_dog"):
        broad = kind in ("duck","goose","swan")
        m.stroke([(.499,height-.016,0,.048,.073),(.57,height-.03,0,.041,.062),
                  (end-.032,height-.049,0,.023,.062 if broad else .019),
                  (end,height-.058,0,.008,.04 if broad else .003)],bill,.48,14,4,(0,1,0))
        m.stroke([(.5,height-.064,0,.025,.058),(.58,height-.071,0,.017,.055),
                  (end-.018,height-.068,0,.006,.044 if broad else .002)],bill,.55,12,3,(0,1,0))
    for s in SIDES:
        if kind in ("owl","kakapo"):
            m.oval((.464,height,.099*s),(.079,.15,.129),"e9cea0" if kind=="owl" else "c1bd65")
            m.eye((.538,height+.024,.091*s),.049 if kind=="owl" else .03,"d7952e",.96)
            for j in range(12):
                a = -.12+j*.26
                m.oval((.481,height+.146*np.cos(a),s*(.096+.111*np.sin(a))),(.03,.029,.025),flight)
        else:
            m.eye((.47,height+.019,.101*s),.022,"b3894e" if not water else "473936",.52)
        if kind=="vulture":
            for j in range(10):
                m.oval((.34-.095*np.cos(j*.34),h+.24,.157*s*np.sin(j*.34)),(.064,.085,.047),"d7cbb5",-18)
        m.oval((.573,height-.014,.052*s),(.017,.007,.006),"553a2b",7)
        if kind=="guineafowl":
            for j in range(7):
                for i in range(6):
                    m.oval((-.219+j*.059,h-.04+i*.03,s*(.227-.003*(j-3)**2)),.009,"e4e4d7")
        # Coverts overlap the longer primaries, with a contrasting speculum on ducks.
        m.oval((-.036,h+.025,.16*s),(.32,.138,.068),flight,7)
        for j in range(0 if kind in ("kiwi","beak_dog") else 9):
            y = h+.141-j*.024
            z = .171+.061*np.sin(j*.34)
            color = ("234985" if 2<=j<=5 else "eee5d6") if kind=="duck" else flight
            m.stroke([(.172,y-.05,.163*s,.045,.023),(-.132,y,z*s,.046,.019),
                      (-.29,y+.028,(z-.031)*s,.04,.015),((-.851 if kind=="albatross" else -.511)+j*.029,y+.076,(z-.126)*s,.002,.002)],
                     (color,tip),.83,8,3,(0,1,0))
        for j in range(7):
            m.oval((.104,h+.113-j*.026,s*(.191+.035*np.sin(j*.51))),(.144,.035,.023),
                   (flight,down),-22+j*4,.86,8,6)
        x = -.052+.058*s
        z = .093*s
        m.stroke([(0,h-.074,z,.072),(x-.029,.165+lift,z,.026),
                  (x-.043,.123+lift,z,.02),(x+.012,.03,z,.014)],foot,.62,8)
        if kind=="stork":
            m.oval((x-.052,.127+lift,z),(.033,.031,.023),"b4472f")
        if kind in ("parrot","kakapo","owl"):
            for toe in (-1,1):
                m.stroke([(x+.014,.03,z,.012),(x-.074,.018,z+.025*toe,.011),
                          (x-.084,.002,z+.034*toe,.003)],foot)
        if water:
            m.oval((x+.082,.019,z),(.112,.018,.069),foot,-3)
        for j in ((-1,1) if kind in ("parrot","kakapo","owl") else (-1,0,1)):
            m.stroke([(x+.011,.032,z,.015),(x+.084,.017,z+j*.031,.011),
                      (x+.172-abs(j)*.025,.008,z+j*.065,.003)],foot,.57,6)
    if kind=="peafowl":
        for j in range(-13,14):
            a = j*.092
            y,z = np.cos(a),np.sin(a)
            m.stroke([(-.32,h+.02,0,.025,.016),(-.62,h+.66*y,.66*z,.043,.027),
                      (-.85,h+1.03*y,1.03*z,.062,.026),(-.91,h+1.16*y,1.16*z,.004,.003)],
                      ("163836","3b8c6a"),.54,10,4,(0,-z,y))
            for x,r,c in [(-.817,.054,"bf9148"),(-.794,.04,"2687a9"),(-.785,.024,"163372")]:
                m.oval((x,h+1.02*y,1.02*z),(.019,r,r),c,finish=.37)
        for j in range(-2,3):
            m.stroke([(.368,height+.092,0,.007),(.281,height+.23,j*.026,.011)],"26767d")
    elif kind in ("kiwi","dodo","beak_dog"):
        if kind=="dodo":
            for j in range(8):
                m.oval((-.426,h+.186,.029*(j-3.5)),(.136,.044,.028),"ede0c7",-61)
    elif fowl:
        red = "bd2720"
        m.oval((.37,height+.109,0),(.116,.053,.032),red,10)
        for j in range(5):
            m.oval((.303+j*.042,height+.137,0),(.027,.042+.023*np.sin(.9*j),.021),red,-19)
        for s in SIDES:
            m.oval((.491,height-.127,.044*s),(.054,.101,.038),red,9)
        if turkey:
            m.stroke([(.501,height+.092,0,.037),(.576,height+.03,.015,.028),
                      (.609,height-.103,.026,.009)],red)
            for a in np.linspace(-1.39,1.39,21):
                y,z = np.cos(a),np.sin(a)
                m.stroke([(-.314,h+.047,0,.026,.013),(-.449,h+.248*y,.235*z,.051,.021),
                          (-.588,h+.529*y,.517*z,.059,.022),(-.61,h+.56*y,.56*z,.015,.01)],
                         (down,"c49d72"),.86,8,3,(0,-z,y))
                m.oval((-.563,h+.471*y,.463*z),(.026,.048,.051),tip,-17,.89,8,5)
        else:
            for j in range(10):
                z = (j-4.5)*.025
                m.stroke([(-.21,h+.075,0,.064,.025),(-.45,h+.278-abs(z),z,.063,.022),
                          (-.602,h+.342-abs(z),z*1.29,.044,.015),
                          (-.745,h+.163-abs(z),z*1.6,.002,.001)],
                         (flight,"1c423f"),.86,9,4,(0,1,0))
    else:
        for j in range(7):
            z = (j-3)*.037
            m.stroke([(-.251,h+.04,z*.3,.051,.03),(-.456,h+.093,z,.025,.043),
                      (-.58 if water else -.761,h+.139,z*1.5,.007,.014)],
                     (down,tip),.85,8,3,(0,1,0))
