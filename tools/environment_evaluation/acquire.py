import requests,json,html,re
from pathlib import Path
root=Path('tools/environment_evaluation');headers={'User-Agent':'VisionPath research evaluation/1.0'}
terms={'corridor':'filetype:bitmap university corridor hallway','room':'filetype:bitmap classroom interior school','office':'filetype:bitmap office room interior','door':'filetype:bitmap building door shutter window'}
manifest=[]
for group,term in terms.items():
 p={'action':'query','generator':'search','gsrsearch':term,'gsrnamespace':6,'gsrlimit':4,'prop':'imageinfo','iiprop':'url|extmetadata','iiurlwidth':900,'format':'json'}
 r=requests.get('https://commons.wikimedia.org/w/api.php',params=p,headers=headers,timeout=45);r.raise_for_status()
 for idx,page in enumerate(r.json().get('query',{}).get('pages',{}).values()):
  info=page['imageinfo'][0];meta=info.get('extmetadata',{}); url=info.get('thumburl');license=meta.get('LicenseShortName',{}).get('value','unknown')
  if not url or not license.startswith(('CC BY','Public domain')):continue
  r=requests.get(url,headers=headers,timeout=45);r.raise_for_status();name=f'{group}_{idx}.jpg';(root/name).write_bytes(r.content)
  author=html.unescape(re.sub('<[^>]+>','',meta.get('Artist',{}).get('value','unknown')))
  manifest.append({'file':name,'category':group,'title':page['title'],'source':info.get('descriptionurl'),'author':author,'license':license,'license_url':meta.get('LicenseUrl',{}).get('value')})
(root/'image_sources.json').write_text(json.dumps(manifest,indent=2,ensure_ascii=False),encoding='utf8');print('downloaded',len(manifest))
