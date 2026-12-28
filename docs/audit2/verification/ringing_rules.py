"""A25の抑制方式の比較 (参照計算)。星の光量・輪の深さと、雑音の偏り・分散を測る。本番コードの計測は warp.py と ringing.py。"""
import numpy as np
from scipy.special import erf
rng=np.random.default_rng(25); n=240
def ker(x,m):
    x=abs(x)
    if m==2: return np.where(x<1,((1.5*x-2.5)*x)*x+1,np.where(x<2,((-.5*x+2.5)*x-4)*x+2,0))
    return np.where(x<m,np.sinc(x)*np.sinc(x/m),0)
gx,gy=np.meshgrid(np.arange(20,n-19,24.),np.arange(20,n-19,24.)); X,Y=gx.ravel()+rng.uniform(-.5,.5,gx.size),gy.ravel()+rng.uniform(-.5,.5,gx.size)
def field(fw,X,Y,amp):
    s=fw/2.35482; g=lambda c:.5*np.diff(erf((np.arange(n+1)[None]-c[:,None])/(s*2**.5)),axis=1); return 2*np.pi*s*s*amp*np.einsum("ny,nx->yx",g(Y),g(X))
def interp(im,dx,dy,m,rule):
    o=np.arange(-3,5); P=np.stack([[np.roll(im,(-j,-i),(0,1)) for i in o] for j in o]) # y,x,H,W
    w=ker(o-dy,m)[:,None]*ker(o-dx,m)[None]; w/=w.sum(); use=abs(w)>1e-6; v=np.einsum("ji,jihw->hw",w,P)
    c=P[3:5,3:5].reshape(4,n,n); lo,hi=c.min(0),c.max(0);
    S=np.where(use[...,None,None],P,-1).reshape(64,n,n).max(0)
    if rule=="none": return v
    if rule=="both": return np.clip(v,lo,hi)
    if rule=="low": return np.maximum(v,lo)
    if rule=="siril":
        b=(1-dx)*(1-dy)*P[3,3]+dx*(1-dy)*P[3,4]+(1-dx)*dy*P[4,3]+dx*dy*P[4,4]; return np.where(v<.98*b,b,v)
    a,b=rule; r=(S-hi)/np.maximum(hi-lo,1e-7); g=np.clip((r-a)/(b-a),0,1); return v+g*(np.maximum(v,lo)-v)
if __name__=="__main__":
    rules=["none","both","low","siril",(4,8),(6,12),(10,20)]
    for m in (2,3,4):
        for r in rules:
            q=[];
            for t in range(5):
                dx,dy=rng.uniform(0,1,2); im=.02+field(1.8,X+dx,Y+dy,.4); v=interp(im,dx,dy,m,r); f=[]
                for x,y in zip(X,Y):
                    i,j=int(x),int(y); p=v[j-9:j+10,i-9:i+10]-.02; f.append((p.sum()/(.4*2*np.pi*(1.8/2.35482)**2)-1,p.min()/.4))
                z=.02+.002*rng.standard_normal((n,n)); u=interp(z,dx,dy,m,r); f=np.array(f); q.append((100*f[:,0].mean(),100*f[:,0].std(),100*f[:,1].min(),(u.mean()-z.mean())/.002,u.var()/.002**2))
            q=np.array(q); print(m,r,"星: 光量%+.2f±%.2f%% 沈み%.2f%%"%(q[:,0].mean(),q[:,1].mean(),q[:,2].min()),"| 雑音: 偏り%+.3fσ 分散比%.3f"%tuple(q[:,3:].mean(0)))
