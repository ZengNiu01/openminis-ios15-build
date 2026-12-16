#!/usr/bin/env python3
"""Render user-supplied cow-M artwork; original design remains unchanged.
Requires Pillow and numpy only. Source artwork is stored with the project.
"""
from pathlib import Path
from PIL import Image,ImageFilter,ImageDraw,ImageOps
import numpy as np,json,hashlib
R=Path(__file__).resolve().parents[1]
SOURCE=R/'assets/branding/cow-m-source.png'
OUT=R/'src/ios/Assets.xcassets/AppIcon.appiconset'
ALT=R/'src/ios/Resources/AlternateIcons'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def subject():
 im=Image.open(SOURCE).convert('RGB')
 # Crop excludes lower-right source watermark, not the emblem itself.
 im=im.crop((250,290,1745,1660))
 a=np.asarray(im).astype(np.float32);minimum=a.min(axis=2)
 alpha=np.clip((249-minimum)/10,0,1)
 # White source background/negative space disappears; opaque colored edges
 # and the emblem's existing internal relief remain intact.
 mask=Image.fromarray((alpha*255).astype('uint8'))
 box=mask.point(lambda x:255 if x>30 else 0).getbbox()
 im=im.crop(box).convert('RGBA');mask=mask.crop(box)
 im.putalpha(mask)
 im.thumbnail((800,800),Image.Resampling.LANCZOS)
 return im
def background(dark=False):
 yy,xx=np.mgrid[0:1024,0:1024];x=xx/1023;y=yy/1023
 if dark:
  base=np.zeros((1024,1024,3))+np.array([28,32,41]);base+=((1-x)*10+(1-y)*8)[...,None]
 else:
  shade=(x*.35+y*.65)[...,None]
  base=np.array([253,254,255])*(1-shade)+np.array([231,234,242])*shade
 for cx,cy,sigma,color in [(.38,.64,.12,[30,190,255]),(.52,.64,.15,[177,90,246]),(.70,.64,.12,[255,176,94])]:
  glow=np.exp(-((x-cx)**2+(y-cy)**2)/(2*sigma*sigma))
  strength=.18 if dark else .25
  base=base*(1-glow[...,None]*strength)+np.array(color)*glow[...,None]*strength
 return Image.fromarray(np.clip(base,0,255).astype('uint8')).convert('RGBA')
def render(dark=False,tinted=False):
 icon=subject();canvas=background(dark)
 x=(1024-icon.width)//2;y=(1024-icon.height)//2+10
 mask=Image.new('L',(1024,1024));mask.paste(icon.getchannel('A'),(x,y))
 # Contact shadow gives the large M weight; a wider ambient shadow floats it.
 ambient=mask.filter(ImageFilter.GaussianBlur(24)).point(lambda a:int(a*(.46 if dark else .22)))
 shadow=Image.new('RGBA',(1024,1024),(4,12,22,0));shadow.putalpha(ambient)
 canvas.alpha_composite(shadow,(0,24))
 contact=mask.filter(ImageFilter.GaussianBlur(5)).point(lambda a:int(a*.12))
 layer=Image.new('RGBA',(1024,1024),(0,0,0,0));layer.putalpha(contact)
 canvas.alpha_composite(layer,(0,6));canvas.alpha_composite(icon,(x,y))
 if tinted:canvas=ImageOps.grayscale(canvas.convert('RGB')).convert('RGB')
 return canvas.convert('RGB')
def main():
 OUT.mkdir(parents=True,exist_ok=True);ALT.mkdir(parents=True,exist_ok=True)
 light=render();dark=render(True);tinted=render(True,True)
 mapping={'Icon-1024.png':light,'Icon-1024-Dark.png':dark,'Icon-1024-Tinted.png':tinted}
 for n,im in mapping.items():im.save(OUT/n,optimize=True)
 for n in ['AppIcon-Light.png','AppIcon-LegacyLight.png']:light.save(ALT/n,optimize=True)
 for n in ['AppIcon-Dark.png','AppIcon-LegacyDark.png']:dark.save(ALT/n,optimize=True)
 for n in ['Icon-full.png','Icon-full-expanded.png','Icon-full-expanded2.png']:
  p=OUT/n;size=Image.open(p).size if p.exists() else (1024,1024)
  light.resize(size,Image.Resampling.LANCZOS).save(p,optimize=True)
 for n in ['Icon-full-dark.png','Icon-full-dark-expanded.png','Icon-full-dark-expanded2.png']:
  p=OUT/n;size=Image.open(p).size if p.exists() else (1024,1024)
  dark.resize(size,Image.Resampling.LANCZOS).save(p,optimize=True)
 branding=R/'assets/branding';light.save(branding/'minis-cow-icon.png',optimize=True)
 light.resize((256,256),Image.Resampling.LANCZOS).save(branding/'minis-cow-package-icon.png',optimize=True)
 preview=Image.new('RGB',(1100,580),(225,228,233));draw=ImageDraw.Draw(preview)
 for i,(title,im) in enumerate([('Light',light),('Dark',dark),('Tinted',tinted)]):
  small=im.resize((320,320),Image.Resampling.LANCZOS)
  rounded=Image.new('L',(320,320));ImageDraw.Draw(rounded).rounded_rectangle((0,0,319,319),radius=70,fill=255)
  preview.paste(small,(30+i*365,60),rounded);draw.text((30+i*365,405),title,fill=(30,35,43))
  small64=im.resize((64,64),Image.Resampling.LANCZOS);preview.paste(small64,(30+i*365,450))
 preview.save(branding/'icon-preview.jpg',quality=94)
 data={'sourceSHA256':sha(SOURCE),'design':'cow M preserved; pearl/rainbow soft light background, contact/ambient shadows; watermark outside crop',
       'outputs':{str(p.relative_to(R)):sha(p) for p in list(OUT.glob('*.png'))+list(ALT.glob('*.png'))+list(branding.glob('*icon.png'))}}
 (branding/'ICON-VERIFICATION.json').write_text(json.dumps(data,indent=2)+'\n')
 print('Rendered light/dark/tinted app icons, four alternate icons, full variants and package icon')
if __name__=='__main__':main()
