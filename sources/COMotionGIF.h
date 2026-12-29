// CharaOverlay Studio — standalone bounded GIF media codec (MIT).
// Each output frame uses a local adaptive palette, index 0 transparent,
// and disposal 2 so the previous pose is cleared. This is ordinary media I/O.
#pragma once
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#define COMG_MAX_BYTES (24u*1024u*1024u)
#define COMG_MAX_FRAMES 240u
#define COMG_INPUT_PIXELS (4u*1024u*1024u)
typedef struct { uint8_t *p; size_t n,cap; int failed; } COMGBuffer;
static inline int comg_append(COMGBuffer *b,const void *p,size_t l) {
    if(b->failed||l>COMG_MAX_BYTES-b->n) { b->failed=1;return 0; }
    if(b->n+l>b->cap){size_t c=b->cap?b->cap:4096;while(c<b->n+l){c*=2;if(c>COMG_MAX_BYTES)c=COMG_MAX_BYTES;}
        void *q=realloc(b->p,c);if(!q){b->failed=1;return 0;}b->p=(uint8_t*)q;b->cap=c;}
    if(l)memcpy(b->p+b->n,p,l);
    b->n+=l;return 1;
}
static inline void comg_byte(COMGBuffer *b,unsigned n){uint8_t a=(uint8_t)n;comg_append(b,&a,1);}
static inline void comg_word(COMGBuffer *b,unsigned n){comg_byte(b,n);comg_byte(b,n>>8);}
static inline void comg_begin(COMGBuffer *b,unsigned w,unsigned h){
    comg_append(b,"GIF89a",6);comg_word(b,w);comg_word(b,h);
    const uint8_t extra[]={0xf0,0,0, 0,0,0, 0,0,0, 0x21,0xff,11,'N','E','T','S','C','A','P','E','2','.','0',3,1,0,0,0};
    comg_append(b,extra,sizeof(extra));
}
typedef struct {uint32_t count,rs,gs,bs;} COMGBin;
typedef struct {uint16_t begin;uint32_t end;uint32_t score;uint8_t axis;uint8_t cut;} COMGBox;
static inline int comg_chan(unsigned v,int a){return (v>>(10-5*a))&31;}
static inline void comg_measure(COMGBox *q,const uint16_t *ids,const COMGBin *hist){
    uint32_t dist[3][32]={0},total=0; int lo[3]={31,31,31},hi[3]={0,0,0};
    for(unsigned i=q->begin;i<q->end;i++){unsigned id=ids[i],n=hist[id].count;total+=n;
        for(int a=0;a<3;a++){int k=comg_chan(id,a);dist[a][k]+=n;if(k<lo[a])lo[a]=k;if(k>hi[a])hi[a]=k;}}
    int a=0;for(int j=1;j<3;j++)if(hi[j]-lo[j]>hi[a]-lo[a])a=j;
    int k=lo[a];uint32_t sum=0;for(;k<hi[a]-1;k++){sum+=dist[a][k];if(sum*2>=total)break;}
    q->axis=(uint8_t)a;q->cut=(uint8_t)k;q->score=(hi[a]-lo[a])*(hi[a]-lo[a])*total;
}
static inline unsigned comg_unpre(unsigned v,unsigned a){unsigned t=(v*255u+a/2)/a;return t<255?t:255;}
typedef struct {uint8_t bytes[255];unsigned n,nbits;uint32_t bits;COMGBuffer *out;} COMGBits;
static inline void comg_data_byte(COMGBits *b,uint8_t v){
    b->bytes[b->n++]=v;if(b->n==255){comg_byte(b->out,255);comg_append(b->out,b->bytes,255);b->n=0;}
}
static inline void comg_code(COMGBits *b,unsigned v,unsigned width){
    b->bits|=v<<b->nbits;b->nbits+=width;while(b->nbits>=8){comg_data_byte(b,b->bits&255u);b->bits>>=8;b->nbits-=8;}
}
static inline void comg_enc_lzw(COMGBuffer *out,const uint8_t *indices,unsigned stride,unsigned x,unsigned y,unsigned w,unsigned h,unsigned m){
    int32_t keys[8192];uint16_t vals[8192]; memset(keys,-1,sizeof(keys));
    unsigned clear=1u<<m,end=clear+1,next=end+1,width=m+1,decNext=end+1; int have=0,prev=-1;
    COMGBits b={0};b.out=out;comg_byte(out,m);comg_code(&b,clear,width);
    for(unsigned j=0;j<h;j++)for(unsigned i=0;i<w;i++){
        unsigned ch=indices[(y+j)*stride+x+i];if(prev<0){prev=(int)ch;continue;}
        unsigned key=((unsigned)prev<<8)|ch,slot=(key*2654435761u)>>19;
        while(keys[slot]>=0&&(unsigned)keys[slot]!=key)slot=(slot+1)&8191;
        if(keys[slot]>=0){prev=vals[slot];continue;}
        comg_code(&b,(unsigned)prev,width);if(have&&decNext<4096){decNext++;if(width<12&&decNext==(1u<<width))width++;}have=1;
        if(next<4096){keys[slot]=(int32_t)key;vals[slot]=(uint16_t)next++;}
        else{comg_code(&b,clear,width);memset(keys,-1,sizeof(keys));next=decNext=end+1;width=m+1;have=0;}
        prev=(int)ch;
    }
    if(prev>=0){comg_code(&b,(unsigned)prev,width);if(have&&decNext<4096&&++decNext==(1u<<width)&&width<12)width++;}
    comg_code(&b,end,width);if(b.nbits)comg_data_byte(&b,b.bits&255u);
    if(b.n){comg_byte(out,b.n);comg_append(out,b.bytes,b.n);}comg_byte(out,0);
}
// premultiplied RGBA8, tightly packed, top-down; representable alpha is 1-bit.
static inline int comg_frame(COMGBuffer *out,const uint8_t *rgba,unsigned w,unsigned h,unsigned delay) {
    if(!rgba||!w||!h||w>1024||h>1024||delay<1||delay>65535)return 0;
    size_t pixels=(size_t)w*h;COMGBin *hist=(COMGBin*)calloc(32768,sizeof(COMGBin));uint16_t *ids=(uint16_t*)malloc(32768*sizeof(uint16_t));
    uint8_t *lut=(uint8_t*)calloc(32768,1),*indices=(uint8_t*)calloc(pixels,1);
    if(!hist||!ids||!lut||!indices){free(hist);free(ids);free(lut);free(indices);return 0;}
    unsigned used=0,x0=w,y0=h,x1=0,y1=0;
    for(unsigned j=0;j<h;j++)for(unsigned i=0;i<w;i++){const uint8_t *p=rgba+4*((size_t)j*w+i);unsigned a=p[3];if(a<128)continue;
        unsigned r=comg_unpre(p[0],a),g=comg_unpre(p[1],a),b=comg_unpre(p[2],a);
        unsigned k=((r>>3)<<10)|((g>>3)<<5)|(b>>3);COMGBin *v=hist+k;if(!v->count)ids[used++]=(uint16_t)k;
        v->count++;v->rs+=r;v->gs+=g;v->bs+=b;if(i<x0)x0=i;if(i>x1)x1=i;if(j<y0)y0=j;if(j>y1)y1=j;
    }
    uint8_t palette[768]={0};unsigned n=used?1:0; COMGBox boxes[255]={{0,0,0,0,0}};
    if(n){boxes[0].end=used;comg_measure(boxes,ids,hist);}
    while(n<255){unsigned best=0;for(unsigned i=1;i<n;i++)if(boxes[i].score>boxes[best].score)best=i;
        if(!n||!boxes[best].score)break;
        COMGBox *b=boxes+best;unsigned i=b->begin,j=b->end;
        while(i<j){if(comg_chan(ids[i],b->axis)<=b->cut)i++;else{uint16_t t=ids[i];ids[i]=ids[--j];ids[j]=t;}}
        if(i<=b->begin||i>=b->end){b->score=0;continue;}
        boxes[n].begin=(uint16_t)i;boxes[n].end=b->end;b->end=i;comg_measure(b,ids,hist);comg_measure(boxes+n,ids,hist);n++;
    }
    for(unsigned i=0;i<n;i++){unsigned sum=0,rs=0,gs=0,bs=0;for(unsigned j=boxes[i].begin;j<boxes[i].end;j++){unsigned k=ids[j];COMGBin v=hist[k];sum+=v.count;rs+=v.rs;gs+=v.gs;bs+=v.bs;lut[k]=(uint8_t)(i+1);}
        palette[3*(i+1)]=(uint8_t)((rs+sum/2)/sum);palette[3*(i+1)+1]=(uint8_t)((gs+sum/2)/sum);palette[3*(i+1)+2]=(uint8_t)((bs+sum/2)/sum);}
    for(size_t k=0;k<pixels;k++){const uint8_t *p=rgba+4*k;unsigned a=p[3];if(a<128)continue;
        unsigned idx=((comg_unpre(p[0],a)>>3)<<10)|((comg_unpre(p[1],a)>>3)<<5)|(comg_unpre(p[2],a)>>3);indices[k]=lut[idx];}
    unsigned bits=1;while((1u<<bits)<n+1)bits++;
    const uint8_t gce[]={0x21,0xf9,4,9};comg_append(out,gce,4);comg_word(out,delay);comg_byte(out,0);comg_byte(out,0);
    // Full logical-screen descriptors also work with readers that expose raw subframes.
    x0=0; y0=0; x1=w-1; y1=h-1;
    comg_byte(out,0x2c);comg_word(out,x0);comg_word(out,y0);comg_word(out,x1-x0+1);comg_word(out,y1-y0+1);
    comg_byte(out,0x80|(bits-1));comg_append(out,palette,3*(1u<<bits));comg_enc_lzw(out,indices,w,x0,y0,x1-x0+1,y1-y0+1,bits<2?2:bits);
    free(hist);free(ids);free(lut);free(indices);return !out->failed;
}
// Only the GIF89a image subset is accepted. Compose local rectangles with
// transparency, interlace and disposal modes 0–3, including restore-previous.
typedef struct {const uint8_t *p;size_t n,at;} COMGRead;
static inline const uint8_t *comg_take(COMGRead *r,size_t n){if(n>r->n-r->at)return NULL;const uint8_t *q=r->p+r->at;r->at+=n;return q;}
static inline unsigned comg_u16(const uint8_t *p){return (unsigned)p[0]|((unsigned)p[1]<<8);}
typedef struct {COMGRead *r;const uint8_t *p;unsigned remaining;int ended;} COMGBlock;
static inline int comg_nextdata(COMGBlock *b){
    if(b->ended)return -1;
    if(!b->remaining){const uint8_t *s=comg_take(b->r,1);if(!s||!*s){b->ended=s?1:2;return -1;}b->p=comg_take(b->r,*s);if(!b->p){b->ended=2;return -1;}b->remaining=*s;}
    b->remaining--;return *b->p++;
}
static inline int comg_finishdata(COMGBlock *b){
    if(b->ended)return b->ended==1;
    for(;;){const uint8_t *s=comg_take(b->r,1);if(!s)return 0;if(!*s)return 1;if(!comg_take(b->r,*s))return 0;}
}
static inline int comg_lzw_read(COMGRead *r,unsigned mb,uint8_t *dst,size_t need){
    if(mb<2||mb>8)return 0;
    COMGBlock b={r,NULL,0,0};uint16_t prefix[4096];uint8_t suffix[4096],stack[4096];
    unsigned clear=1u<<mb,end=clear+1,next=end+1,width=mb+1,first=0,bits=0;uint32_t packed=0;int prev=-1;size_t pos=0;
    for(;;){
        while(bits<width){int c=comg_nextdata(&b);if(c<0)return 0;packed|=(uint32_t)c<<bits;bits+=8;}
        unsigned code=packed&((1u<<width)-1);packed>>=width;bits-=width;
        if(code==clear){prev=-1;next=end+1;width=mb+1;continue;}
        if(code==end)return pos==need&&comg_finishdata(&b);
        if(code>next||code>=4096||(prev<0&&code>=clear))return 0;
        unsigned v=code,sp=0;
        if(v==next){if(prev<0)return 0;stack[sp++]=(uint8_t)first;v=(unsigned)prev;}
        while(v>=clear){if(v<=end||v>=next||sp>=4095)return 0;stack[sp++]=suffix[v];v=prefix[v];}
        first=v;stack[sp++]=(uint8_t)v;if(sp>need-pos)return 0;
        while(sp)dst[pos++]=stack[--sp];
        if(prev>=0&&next<4096){prefix[next]=(uint16_t)prev;suffix[next]=(uint8_t)first;next++;if(width<12&&next==(1u<<width))width++;}
        prev=(int)code;
    }
}
static inline void comg_fill(uint8_t *canvas,unsigned stride,unsigned x,unsigned y,unsigned w,unsigned h,const uint8_t color[4]){
    for(unsigned j=0;j<h;j++)for(unsigned i=0;i<w;i++)memcpy(canvas+4*((size_t)(y+j)*stride+x+i),color,4);
}
typedef int (*COMGDecodedFrame)(void*,const uint8_t*,unsigned,unsigned,unsigned,unsigned);
static inline int comg_decode(const uint8_t *bytes,size_t length,COMGDecodedFrame cb,void *ctx,unsigned *framesOut){
    if(!bytes||length<13||length>COMG_MAX_BYTES||(memcmp(bytes,"GIF87a",6)&&memcmp(bytes,"GIF89a",6)))return 0;
    COMGRead r={bytes,length,13};unsigned w=comg_u16(bytes+6),h=comg_u16(bytes+8);
    if(!w||!h||w>4096||h>4096||(uint64_t)w*h>COMG_INPUT_PIXELS)return 0;
    unsigned gsize=bytes[10]&128?2u<<(bytes[10]&7):0;const uint8_t *gpal=comg_take(&r,3*gsize);if(!gpal)return 0;
    unsigned delay=10,disp=0,bgidx=bytes[11],frames=0,prevX=0,prevY=0,prevW=0,prevH=0,prevDisp=0;int trans=-1,ok=0;
    uint8_t *canvas=cb?(uint8_t*)calloc((size_t)w*h,4):NULL,*prev=NULL,prevBg[4]={0};
    if(cb&&!canvas)return 0;
    while(r.at<r.n){const uint8_t *m=comg_take(&r,1);
        if(*m==0x3b){ok=frames>0;break;}
        if(*m==0x21){const uint8_t *lab=comg_take(&r,1);if(!lab)break;
            if(*lab==0xf9){const uint8_t *a=comg_take(&r,6);if(!a||a[0]!=4||a[5]!=0)break;
                disp=(a[1]>>2)&7;if(disp>3)break;delay=comg_u16(a+2);if(!delay)delay=10;trans=(a[1]&1)?a[4]:-1;
            }else{if(*lab==1)break;/* Plain-text graphics are not raster sprites. */COMGBlock b={&r,NULL,0,0};if(!comg_finishdata(&b))break;}
            continue;
        }
        if(*m!=0x2c||frames>=COMG_MAX_FRAMES)break;
        const uint8_t *desc=comg_take(&r,9);if(!desc)break;
        unsigned x=comg_u16(desc),y=comg_u16(desc+2),iw=comg_u16(desc+4),ih=comg_u16(desc+6);
        if(!iw||!ih||x+iw>w||y+ih>h)break;
        unsigned size=desc[8]&128?2u<<(desc[8]&7):gsize;const uint8_t *pal=desc[8]&128?comg_take(&r,3*size):gpal;
        const uint8_t *mb=comg_take(&r,1);if(!size||!pal||!mb||*mb<2||*mb>8||(trans>=0&&(unsigned)trans>=size))break;
        if(!cb){COMGBlock b={&r,NULL,0,0};if(!comg_finishdata(&b))break;}
        else {
            uint8_t bg[4]={0};
            if(trans<0&&bgidx<gsize){memcpy(bg,gpal+3*bgidx,3);bg[3]=255;}
            if(!frames&&bg[3])comg_fill(canvas,w,0,0,w,h,bg);
            if(prevDisp==2)comg_fill(canvas,w,prevX,prevY,prevW,prevH,prevBg);
            if(prevDisp==3&&prev)for(unsigned j=0;j<prevH;j++)memcpy(canvas+4*((size_t)(prevY+j)*w+prevX),prev+(size_t)j*prevW*4,(size_t)prevW*4);
            free(prev);prev=NULL;
            if(disp==3){prev=(uint8_t*)malloc((size_t)iw*ih*4);if(!prev)break;for(unsigned j=0;j<ih;j++)memcpy(prev+(size_t)j*iw*4,canvas+4*((size_t)(y+j)*w+x),iw*4);}
            uint8_t *indices=(uint8_t*)malloc((size_t)iw*ih);if(!indices)break;
            if(!comg_lzw_read(&r,*mb,indices,(size_t)iw*ih)){free(indices);break;}
            unsigned pos=0;int valid=1;int inter=(desc[8]&64)!=0;
            const int starts[]={0,4,2,1},strides[]={8,8,4,2};
            for(int pass=0;pass<(inter?4:1);pass++)for(unsigned j=inter?starts[pass]:0;j<ih;j+=inter?strides[pass]:1){
                uint8_t *row=canvas+4*((size_t)(y+j)*w+x);
                for(unsigned i=0;i<iw;i++){int k=indices[pos++];if(k==trans)continue;if((unsigned)k>=size){valid=0;break;}
                    memcpy(row+4*i,pal+3*k,3);row[4*i+3]=255;}
                if(!valid)break;
            }
            free(indices);if(!valid||!cb(ctx,canvas,w,h,delay,frames))break;
            prevX=x;prevY=y;prevW=iw;prevH=ih;prevDisp=disp;memcpy(prevBg,bg,4);
        }
        frames++;delay=10;disp=0;trans=-1;
    }
    free(prev);free(canvas);if(framesOut)*framesOut=frames;return ok;
}
static inline double comg_limit(double x,double low,double high){return x<low?low:x>high?high:x;}
static inline uint32_t comg_random(uint32_t *state){uint32_t s=*state?*state:0x39125c31u;s^=s<<13;s^=s>>17;s^=s<<5;*state=s;return s;}
static inline void comg_shuffle(unsigned *p,unsigned n,uint32_t seed){
    while(n>1){unsigned j=comg_random(&seed)%n;--n;unsigned t=p[j];p[j]=p[n];p[n]=t;}
}
static inline void comg_place(const uint8_t *src,unsigned sw,unsigned sh,uint8_t *dst,unsigned w,unsigned h,double x,double y,double zoom,int mirror){
    memset(dst,0,(size_t)w*h*4); double factor=fmin((double)w/sw,(double)h/sh)*zoom;
    // Snap the destination rectangle (not the source) to whole pixels: a moving
    // still keeps the exact same raster dimensions rather than pulsing by one column.
    double rw=fmax(1.,round(sw*factor)),rh=fmax(1.,round(sh*factor));
    double left=round(x*w-rw*.5),top=round(y*h-rh*.5);
    for(int j=(int)fmax(0,ceil(top-.5));j<(int)fmin(h,ceil(top+rh-.5));j++){
        double sy=comg_limit(((double)j+.5-top)*sh/rh-.5,0,sh-1);unsigned y0=(unsigned)sy,y1=y0+1<sh?y0+1:y0;
        double fy=sy-y0;
        for(int i=(int)fmax(0,ceil(left-.5));i<(int)fmin(w,ceil(left+rw-.5));i++){
            double sx=comg_limit(((double)i+.5-left)*sw/rw-.5,0,sw-1);if(mirror)sx=sw-1-sx;
            unsigned x0=(unsigned)sx,x1=x0+1<sw?x0+1:x0;double fx=sx-x0;
            const uint8_t *a=src+4*((size_t)y0*sw+x0),*b=src+4*((size_t)y0*sw+x1),*c=src+4*((size_t)y1*sw+x0),*d=src+4*((size_t)y1*sw+x1);
            for(int k=0;k<4;k++)dst[4*((size_t)j*w+i)+k]=(uint8_t)((1-fy)*((1-fx)*a[k]+fx*b[k])+fy*((1-fx)*c[k]+fx*d[k])+.5);
        }
    }
}

// A still can peek in without animation artwork. Both limits are fully
// transparent (entire sprite outside the clip); the center rests, then retreats.
#define COMG_PEEK_FRAMES 11u
static inline double comg_peek_x(unsigned w,unsigned h,unsigned sw,unsigned sh,double zoom,double target,unsigned frame){
    double factor=fmin((double)w/sw,(double)h/sh)*zoom;
    double half=sw*factor/(2.*w),outside=target<=.5?(-half-1./w):(1.+half+1./w);
    unsigned step=frame<=5?frame:(frame<11?10-frame:0);
    double t=step/5.;double ease=t*t*(3.-2.*t);
    return outside+(target-outside)*ease;
}
static inline int comg_peek(COMGBuffer *out,const uint8_t *src,unsigned sw,unsigned sh,uint8_t *scratch,
                             unsigned w,unsigned h,double x,double y,double zoom,int mirror,unsigned hold,unsigned repeats){
    for(unsigned pass=0;pass<repeats;pass++)for(unsigned frame=0;frame<COMG_PEEK_FRAMES;frame++){
        double px=comg_peek_x(w,h,sw,sh,zoom,x,frame);
        comg_place(src,sw,sh,scratch,w,h,px,y,zoom,mirror);
        if(!comg_frame(out,scratch,w,h,frame==5?(hold?hold:50):5))return 0;
    }return 1;
}
