# Draws the app icon (the duck with its remote) as icon.svg: python3 icon.py
K='#10131c'
def P(d,f,w=1): return ('p',d,f,w)
HEAD=[P('M30 4C48 1 62 0 76 2C92 5 99 24 101 44L74 53C70 28 62 6 44 4Z','#dfe6f0'),
 P('M46 3.2C58 1.6 68 1.200 76 2C86 4 92 12 96 22C84 20 74 21 67 23C62 12 55 5 46 3.200Z','#ffffff',0),
 P('M30 4C48 1 62 0 76 2C92 5 99 24 101 44L74 53C70 28 62 6 44 4Z','none'),
 P('M2.500 51C1 24 8 5 30 4H44C62 6 70 28 74 51Z','#ffffff'),
 P('M9 51C7.500 28 14 12 31 11H43C57 12.500 63.500 30 66.500 51Z','#2c3857'),
 P('M9 51C7.500 28 14 12 31 11H36C24 20 17 34 16.500 51Z','#3d4c73',0),
 P('M1 50H74V58Q74 64 68 64H9Q2.500 64 2 58Z','#ffc21c'),
 P('M74 50L101.500 41V49Q101.500 53 98 54.500L76 63Q74 64 74 61Z','#f29a00'),
 P('M87 47.500V30A5.500 5.500 0 0 1 98 30L99.500 43.500Z','#ffc21c'),
 P('M90 31A2.500 2.500 0 1 0 95 31A2.500 2.500 0 1 0 90 31Z',K,0),
 P('M18 32A18.500 18.500 0 1 0 55 32A18.500 18.500 0 1 0 18 32Z','#59678c'),
 P('M24 32A12.500 12.500 0 1 0 49 32A12.500 12.500 0 1 0 24 32Z','#1c8dff'),
 P('M25 35A12 12 0 0 0 48 35A14 9 0 0 1 25 35Z','#6fd0ff',0),
 P('M29 27A4.200 4.200 0 1 0 37.400 27A4.200 4.200 0 1 0 29 27Z','#fff',0),
 P('M40.500 36.500A1.900 1.900 0 1 0 44.300 36.500A1.900 1.900 0 1 0 40.500 36.500Z','#fff',0)]
def circ(x,y,r,f,w=1): return P(f'M{x-r} {y}A{r} {r} 0 1 0 {x+r} {y}A{r} {r} 0 1 0 {x-r} {y}Z',f,w)
def rr(x,y,w,h,r,f,s=1): return P(f'M{x+r} {y}H{x+w-r}A{r} {r} 0 0 1 {x+w} {y+r}V{y+h-r}A{r} {r} 0 0 1 {x+w-r} {y+h}H{x+r}A{r} {r} 0 0 1 {x} {y+h-r}V{y+r}A{r} {r} 0 0 1 {x+r} {y}Z',f,s)
# our own remote: a screen between two sticks. 100 x 46
def remote(c,hi): return [
 P('M16 3H84C94 3 98 10 99 20L100 34C100.500 42 96 46 90 45C84 44 82 38 77 37H23C18 38 16 44 10 45C4 46 -.5 42 0 34L1 20C2 10 6 3 16 3Z',c),
 P('M16 5.500H84C91 5.500 94.500 9 96 14C90 10 86 10 80 10H20C14 10 10 10 4 14C5.500 9 9 5.500 16 5.500Z',hi,0),
 rr(33,9,34,22,3,'#17d1c0'),P('M36 28L47 11H54L43 28Z','#9ff5ea',0),
 circ(19,21,9.500,'#222a3d'),circ(19,20.500,4.600,'#ffffff',0),circ(81,21,9.500,'#222a3d'),circ(81,20.500,4.600,'#ffffff',0)]
def grp(items,tr,sc,ink):
    a=b=''
    for _,d,f,w in items:
        if w: b+=f'<path d="{d}" fill="#fff" stroke="#fff" stroke-linejoin="round" stroke-width="{(ink+5.2)/sc:.2f}"/>'
        a+=f'<path d="{d}" fill="{f}"'+(f' stroke="{K}" stroke-linejoin="round" stroke-width="{ink/sc:.2f}"' if w else '')+'/>'
    return f'<g transform="{tr}">{b}</g>',f'<g transform="{tr}">{a}</g>'
def wrap(g,k,x,y): return f'<g transform="translate(54 54) scale({k}) translate({-x} {-y})">'+''.join(a for a,b in g)+''.join(b for a,b in g)+'</g>'
def full(rc='#ff6b4a',hi='#ff9a80',ink=1.7):
    body=P('M38 58C36 70 38 81 54 81S72 70 70 58Z','#ffffff'); shade=P('M40 72C42 78.500 47 80 54 80S66 78.500 68 72C62 75 46 75 40 72Z','#d3dcea',0)
    legs=[P('M44 77H50V86H44Z','#59678c'),P('M58 77H64V86H58Z','#59678c')]
    feet=[P('M34 88C34 83 40 81.500 45 82C50 82.500 51.500 85 51.500 88Z','#ffc21c'),P('M56.500 88C56.500 85 58 82.500 63 82C68 81.500 74 83 74 88Z','#ffc21c')]
    g=[grp(legs+feet+[body,shade],'translate(0 -.5)',1,ink),grp(HEAD,'translate(54 41) rotate(-7) scale(.56) translate(-51 -32)',.56,ink),
       grp(remote(rc,hi),'translate(30.500 60.500) scale(.47)',.47,ink),
       grp([P('M25.500 67C24 71 26 75.500 29.500 75.500S34 72 32.800 68.500S27 63 25.500 67Z','#ffffff'),P('M82.500 67C84 71 82 75.500 78.500 75.500S74 72 75.200 68.500S81 63 82.500 67Z','#ffffff')],'',1,ink)]
    return wrap(g,.84,54.5,55.5)
if __name__ == '__main__':
    with open('icon.svg', 'w') as file:
        file.write('<svg xmlns="http://www.w3.org/2000/svg" width="432" height="432" viewBox="0 0 108 108">' + full() + '</svg>')
