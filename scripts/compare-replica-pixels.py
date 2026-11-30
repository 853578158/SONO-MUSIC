#!/usr/bin/env python3
"""Report actual paired pixels. Geometry, flat colors and text remain distinct claims."""
import argparse
import json
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('reference', type=Path)
parser.add_argument('native', type=Path)
parser.add_argument('output', type=Path)
args = parser.parse_args()
reference = json.loads((args.reference / 'states.json').read_text())
native = json.loads((args.native / 'states.json').read_text())
assert reference['commit'] == native['commit'] == 'a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d'
rows = []
for ref, nat in zip(reference['states'], native['states']):
    assert ref['name'] == nat['name']
    a = Image.open(args.reference / (ref['name'] + '.png')).convert('RGB')
    b = Image.open(args.native / (nat['name'] + '.png')).convert('RGB')
    assert a.size == b.size, (ref['name'], a.size, b.size)
    w,h = ref['viewport']
    sx,sy = a.width / w, a.height / h
    aa,bb = np.asarray(a).astype(np.int16),np.asarray(b).astype(np.int16)
    difference = np.abs(aa-bb).max(axis=2)
    # One physical pixel around a source or destination edge is not a flat-color sample.
    def edges(im):
        maximum = np.asarray(im.filter(ImageFilter.MaxFilter(3))).astype(np.int16)
        minimum = np.asarray(im.filter(ImageFilter.MinFilter(3))).astype(np.int16)
        return (maximum-minimum).max(axis=2)>3
    flat = ~(edges(a)|edges(b))
    def region(box):
        mask = Image.new('1',a.size)
        ImageDraw.Draw(mask).rectangle(tuple(int(round(v*(sx if i%2==0 else sy))) for i,v in enumerate(box)),fill=1)
        return np.asarray(mask,dtype=bool)
    def summarize(mask):
        values = difference[mask]
        pure = difference[mask & flat]
        return {'pixels':int(values.size),'meanMaxChannelError':float(values.mean()) if values.size else None,
                'p95MaxChannelError':float(np.percentile(values,95)) if values.size else None,
                'over3Ratio':float((values>3).mean()) if values.size else None,
                'flatColorSamples':int(pure.size),'flatColorMaxError':int(pure.max()) if pure.size else None,
                'flatColorOver3Ratio':float((pure>3).mean()) if pure.size else None}
    scale=max(.72,min(1.25,w/1440,h/900))
    console_w=min(w-32,max(310,421*scale));console_h=max(126,156*scale)
    regions={
        'whole':np.ones(difference.shape,dtype=bool),
        'toolbar':region((0,32,w,100)),
        'capsule':region((24,h/2-96,72,h/2+96)),
        'console':region((w/2-console_w/2,h-32*scale-console_h,w/2+console_w/2,h-32*scale)),
        'scene':region((90,100,w,h-230)),
    }
    rows.append({'name':ref['name'],'viewport':[w,h],'pixelSize':list(a.size),'regions':{key:summarize(value) for key,value in regions.items()}})
    # A diagnostic diff is never used to replace or modify either input capture.
    Image.fromarray(np.minimum(np.abs(aa-bb)*4,255).astype(np.uint8)).save(args.output.parent / (ref['name']+'-difference.png'))
args.output.write_text(json.dumps({'boundary':'Raw pixel statistics with a separate one-physical-pixel flat-color mask; not an overall visual/font/dynamic pass. Original captures retained.','states':rows},ensure_ascii=False,indent=2)+'\n')
for row in rows:
    print(row['name'],{k:round(v['over3Ratio'],4) for k,v in row['regions'].items()})
