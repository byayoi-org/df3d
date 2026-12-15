"""Birds with layered flight feathers, bills, crests and webbed or grasping feet."""
import numpy as np
from sculpt import mix
from herd import SIDES


def bird(m, kind):
    down, flight, tip, head, bill, height = {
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
    water = kind in ("duck","goose","swan")
    fowl = kind in ("chicken","turkey")
    turkey = kind == "turkey"
    foot = bill if water or kind in ("chicken","eagle") else "845943" if turkey else "483a34"
    lift = .35 if kind == "ostrich" else 0
    h = .358+lift
    height += lift
    r = .116 if fowl else .127
    m.mass((0,h,0),(.449,.216 if water else .244,.215),-9 if water else 8)
    m.mass((.216,h+.044,0),(.22,.203,.187),20,.075)
    m.mass((-.32,h+.062,0),(.176,.104,.131),-14,.048)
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
    end = .514+length
    m.stroke([(.499,height-.016,0,.048,.073),(.57,height-.03,0,.041,.062),
              (end-.032,height-.049,0,.023,.062 if water else .019),
              (end,height-.058,0,.008,.04 if water else .003)],bill,.48,14,4,(0,1,0))
    m.stroke([(.5,height-.064,0,.025,.058),(.58,height-.071,0,.017,.055),
              (end-.018,height-.068,0,.006,.044 if water else .002)],bill,.55,12,3,(0,1,0))
    for s in SIDES:
        m.eye((.47,height+.019,.101*s),.022,"b3894e" if not water else "473936",.52)
        m.oval((.573,height-.014,.052*s),(.017,.007,.006),"553a2b",7)
        # Coverts overlap the longer primaries, with a contrasting speculum on ducks.
        m.oval((-.036,h+.025,.16*s),(.32,.138,.068),flight,7)
        for j in range(9):
            y = h+.141-j*.024
            z = .171+.061*np.sin(j*.34)
            color = ("234985" if 2<=j<=5 else "eee5d6") if kind=="duck" else flight
            m.stroke([(.172,y-.05,.163*s,.045,.023),(-.132,y,z*s,.046,.019),
                      (-.29,y+.028,(z-.031)*s,.04,.015),(-.511+j*.029,y+.076,(z-.126)*s,.002,.002)],
                     (color,tip),.83,8,3,(0,1,0))
        for j in range(7):
            m.oval((.104,h+.113-j*.026,s*(.191+.035*np.sin(j*.51))),(.144,.035,.023),
                   (flight,down),-22+j*4,.86,8,6)
        x = -.052+.058*s
        z = .093*s
        m.stroke([(0,h-.074,z,.072),(x-.029,.165+lift,z,.026),
                  (x-.043,.123+lift,z,.02),(x+.012,.03,z,.014)],foot,.62,8)
        if water:
            m.oval((x+.082,.019,z),(.112,.018,.069),foot,-3)
        for j in (-1,0,1):
            m.stroke([(x+.011,.032,z,.015),(x+.084,.017,z+j*.031,.011),
                      (x+.172-abs(j)*.025,.008,z+j*.065,.003)],foot,.57,6)
    if fowl:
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
