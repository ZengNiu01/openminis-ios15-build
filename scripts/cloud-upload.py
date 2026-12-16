#!/usr/bin/env python3
"""Create a new Git repository from the verified cloud delivery, preserving links.
No credential is read. --push is explicit and uses the user's Git credential UI.
"""
from pathlib import Path
import argparse,base64,hashlib,json,os,subprocess,sys
ROOT=Path(__file__).resolve().parents[1]
def git(args,data=None):
 p=subprocess.run(['git',*args],cwd=ROOT,input=data,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
 if p.returncode:raise ValueError(p.stderr.decode(errors='replace'))
 return p.stdout.decode().strip()
def prepare(manifest):
 records=json.loads(manifest.read_text())['files']
 links=[]
 for row in records:
  p=ROOT/row['path']
  if row['kind']=='symlink':
   data=base64.b64decode(row['linkTargetBase64'])
   if p.is_symlink():actual=os.fsencode(os.readlink(p))
   elif p.is_file():actual=p.read_bytes()
   else:raise ValueError('Missing delivery link: '+row['path'])
   if actual!=data:raise ValueError('Changed delivery link target: '+row['path'])
   links.append((row['path'],data))
  else:
   if p.is_symlink() or not p.is_file() or hashlib.sha256(p.read_bytes()).hexdigest()!=row['sha256']:raise ValueError('Changed delivery file: '+row['path'])
 if (ROOT/'.git').exists():raise ValueError('Use a fresh extracted delivery; repository already exists. Existing history will not be overwritten.')
 git(['init','-b','main'])
 git(['config','core.autocrlf','false']);git(['config','core.quotepath','false'])
 git(['add','--all','--force','--','.'])
 for name,data in links:
  blob=git(['hash-object','-w','--stdin'],data)
  git(['update-index','--add','--cacheinfo','120000,'+blob+','+name])
 # Verify committed index modes and blob bytes, not the extraction filesystem's
 # ability to create symlinks. This makes Windows ZIP text-links reviewable.
 for name,data in links:
  stage=git(['ls-files','--stage','--',name])
  if not stage.startswith('120000 '):raise ValueError('Git link mode lost: '+name)
  if subprocess.check_output(['git','show',':'+name],cwd=ROOT)!=data:raise ValueError('Git link target lost: '+name)
 return len(records),len(links)
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--remote',required=True,help='Your empty GitHub repository HTTPS URL');p.add_argument('--push',action='store_true',help='Commit and push using your configured Git authentication');a=p.parse_args()
 if not a.remote.startswith('https://github.com/') or '@' in a.remote or '?' in a.remote:raise ValueError('Use credential-free https://github.com/OWNER/REPO.git')
 n,l=prepare(ROOT/'CLOUD-SOURCE-MANIFEST.json');git(['remote','add','origin',a.remote])
 print('Verified and staged',n,'files including',l,'Git symlinks.')
 print('No model/API secrets or Apple signing credentials are needed by this uploader.')
 if a.push:
  # The user supplies their own Git author identity; do not invent one.
  git(['var','GIT_AUTHOR_IDENT']);git(['commit','-m','Import Minis DevKit cloud build source'])
  subprocess.run(['git','push','-u','origin','main'],cwd=ROOT,check=True)
 else:print('Review git diff --cached --stat, then git commit and git push -u origin main.')
if __name__=='__main__':
 try:main()
 except (ValueError,OSError,subprocess.CalledProcessError) as e:print('Upload stopped:',str(e),file=sys.stderr);raise SystemExit(2)
