import sympy as sp
N,k,m,t,D=sp.symbols('N k m t D',positive=True)
# 1外れ値(D→∞): 値 {0×(N-1), D}
mean=D/N; ss=(N-1)*mean**2+(D-mean)**2
print('母SD', sp.simplify(sp.sqrt(ss/N)), '標本SD', sp.simplify(sp.sqrt(ss/(N-1))))
print('median中心/母SD', sp.simplify(D/sp.sqrt(ss/N)),' mean中心/母SD', sp.simplify((D-mean)/sp.sqrt(ss/N)),' median中心/標本SD', sp.simplify(D/sp.sqrt(ss/(N-1))))
for K in (sp.Rational(5,2),3):
    print(K,[next(n for n in range(3,60) if f(n)>K) for f in (lambda n: n/sp.sqrt(n-1), lambda n: sp.sqrt(n-1), lambda n: sp.sqrt(n))])
from sympy.stats import Normal,density
z=sp.symbols('z'); phi=lambda x: sp.exp(-x**2/2)/sp.sqrt(2*sp.pi)
import scipy.stats as st
a,b=st.norm.ppf(.15),st.norm.ppf(.65); print('horizon bias', (st.norm.pdf(a)-st.norm.pdf(b))/.5)
# MTF
x=sp.symbols('x'); M=(t-1)*m/((2*t-1)*m-t); f=(M-1)*x/((2*M-1)*x-M); print('f(m)=',sp.simplify(f.subs(x,m)),' f(m/(1-b))=',sp.simplify(f.subs(x,m/(1-D))))
print('check .2/.02', float(f.subs({x:(sp.Float(.2)-(sp.Float(.2)-2.8*.02))/(1-(.2-2.8*.02)),m:2.8*.02,t:.2})))
