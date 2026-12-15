"""Byte reference path for the reviewed terrain shader variants."""
import numpy as np


def secondary_bytes(codes):
    q = np.asarray(codes, dtype='i4')
    if np.any((q<0)|(q>7)):
        raise ValueError('Expected 3-bit codes')
    return (q*255//7).astype('u1')


def pack_inputs(normals,raw,under):
    """Only the fields read by the bake variant. Coordinate and reserved bits are zero."""
    n = normals/np.maximum(np.abs(normals).sum(axis=1,keepdims=True),1.e-8)
    xy = n[:,:2]
    folded = (1-np.abs(xy[:,::-1]))*np.where(xy<0,-1,1)
    uv = np.where(n[:,2:]<0,folded,xy)
    x,y = np.floor((uv+1)*31+.5).astype('<u4').T
    a,b,c,s,t = raw[:,:5].astype('<u4').T
    if np.any(raw[:,:3]>=128):
        raise ValueError('Building slot in terrain bake')
    normal = (x<<14)|(y<<20)|(under.astype('<u4')<<31)
    layers = (a<<3)|(b<<13)|(c<<23)|((s>>5)<<10)|((t>>5)<<20)
    return np.column_stack((normal,layers))


def unpack_inputs(words):
    normal,layers = words.T
    xy = np.column_stack(((normal>>14)&63,(normal>>20)&63)).astype('f4')/31-1
    z = 1-np.abs(xy).sum(axis=1,keepdims=True)
    xy -= np.where(xy<0,-1,1)*np.maximum(-z,0)
    xyz = np.column_stack((xy,z))
    ids = np.column_stack([(layers>>s)&127 for s in (3,13,23)]).astype('u1')
    secondary = secondary_bytes(np.column_stack([(layers>>s)&7 for s in (10,20)])).astype('f4')/255
    w = np.column_stack((1-secondary[:,0]-secondary[:,1],secondary))
    return xyz/np.linalg.norm(xyz,axis=1,keepdims=True),ids,w,(normal>>31)!=0


def strict_layers(ids,values):
    # Sparse equivalent of scanning all 224 layers from high to low.
    order = np.argsort(-ids.astype('i4'),kind='stable')
    ids = np.take_along_axis(ids,order,axis=1)
    byte = np.floor(np.clip(np.take_along_axis(values,order,axis=1),0,1)*255+.5).astype('u1')
    for j in range(1,ids.shape[1]):
        same = (ids[:,j]==ids[:,j-1]) & (ids[:,j]!=255)
        byte[same,j] = byte[same,j] | byte[same,j-1]
        byte[same,j-1] = 0
    empty = ~np.any(values>0,axis=1)
    ids[empty,0],byte[empty,0] = 0,255
    leftover = np.cumprod(1-byte.astype('f4')/255,axis=1)
    score = (byte.astype("f4")/255)*np.column_stack((np.ones(len(ids),"f4"),leftover[:,:-1]))
    best = np.argsort(-score,kind='stable')[:,:4]
    keys = np.take_along_axis(ids,best,axis=1)
    keys[np.take_along_axis(score,best,axis=1)==0] = 255
    weights = np.take_along_axis(byte,best,axis=1)
    weights[keys==255] = 0
    order = np.argsort(keys)
    return np.take_along_axis(keys,order,axis=1),np.take_along_axis(weights,order,axis=1)
