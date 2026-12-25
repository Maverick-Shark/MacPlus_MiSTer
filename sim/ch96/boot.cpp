#include "Vboot.h"
#include <iostream>
#include <fstream>
#include <stdexcept>
#include <vector>
#include <cstdlib>
#include <cstring>
using namespace std;

static int frames, lines, pixels, dark, mixed, ticks;
static bool oldvs, oldhs, spinning, found;
static unsigned char ram[1<<20];
static vector<unsigned char> disk;

// Observe PSRAM1 writes on the sampling edge. A boot buffer may have
// been freed or reused by the next frame, so check it while it is live.
static void guestWrite(Vboot &b) {
    unsigned a=b.ram_addr;
    if(b.byte_enable&2) ram[a]=b.ram_din>>8;
    if(b.byte_enable&1) ram[a+1]=b.ram_din;
    if(!spinning || found) return;
    for(unsigned i=0;i<96 && i<=a;i+=2) {
        unsigned base=a-i;
        if(base+96<=sizeof(ram) && ram[base]==disk[0] && !memcmp(ram+base,disk.data(),96)) {
            cout<<"PASS System 6 boot block in Mac RAM at $"<<hex<<base<<dec<<endl;
            found=true;
            return;
        }
    }
}
static void run(Vboot &b, int count) {
    while (count--) {
        b.clk=0; b.eval();
        spinning |= b.motor&1;
        if(b.byte_enable) guestWrite(b);
        b.clk=1; b.eval();
        ++ticks;
        if(!b.pixel) continue;
        if(oldhs && !b.hs) ++lines;
        if(oldvs && !b.vs) {
            if(frames>1 && (pixels!=512*342 || lines!=370))
                throw runtime_error("unexpected Mac video timing");
            if(dark>100 && dark<512*342-100) ++mixed;
            ++frames;
            pixels=dark=lines=0;
        }
        oldvs=b.vs; oldhs=b.hs;
        if(b.de) {
            ++pixels;
            if(!b.green) ++dark;
        }
    }
}

static void word(Vboot &b, int v) {
    b.word=v;
    b.strobe=1; run(b,1);
    b.strobe=0; run(b,5);
    int timeout=100;
    while(b.waiting && timeout--) run(b,1);
    if(b.waiting) throw runtime_error("ioctl_wait timeout");
}

static void finish(Vboot &b) {
    b.fp=0; b.uio=0; run(b,6);
}
static vector<unsigned char> image(const char *file, int size) {
    vector<unsigned char> v(size);
    if(!ifstream(file,ios::binary).read(reinterpret_cast<char*>(v.data()),size))
        throw runtime_error("missing or short test image");
    return v;
}

static void check(Vboot &b, const vector<unsigned char> &v, bool disk) {
    for(unsigned i=0;i<v.size();i+=2) {
        b.inspect=(disk?0:0x200000)+i/2;
        b.eval();
        if((disk?b.disk:b.memory)!=(v[i]*256+v[i+1]))
            throw runtime_error("image mismatch at byte "+to_string(i));
    }
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc,argv);
    if(argc<2) throw runtime_error("expected path to Disk605.dsk");
    const bool extended=std::getenv("CHECK_BOOT_BLOCK")!=nullptr;
    Vboot b;
    auto rom=image("boot0.rom",131072);
    disk=image(argv[1],819200);
    b.reset=1; run(b,80);
    b.reset=0;
    b.fp=1; word(b,0x55); word(b,0); finish(b);
    b.fp=1; word(b,0x53); word(b,1); finish(b);
    b.fp=1; word(b,0x54);
    for(unsigned i=0;i<rom.size();i+=2) word(b,rom[i]+256*rom[i+1]);
    finish(b);
    b.fp=1; word(b,0x53); word(b,0); finish(b);
    check(b,rom,false);
    cout<<"PASS boot0.rom via HPS, 65536 words"<<endl;
    b.uio=1; word(b,0x1d); word(b,disk.size()&65535); word(b,disk.size()>>16);
    word(b,0); word(b,0); finish(b);
    b.uio=1; word(b,0x1c); word(b,0x84); finish(b);
    for(unsigned i=0;i<disk.size();i+=512) {
        int timeout=1000;
        while(!(b.requests&4) && timeout--) run(b,10);
        if(!(b.requests&4) || b.lba!=i/512) throw runtime_error("SD sector handshake");
        b.uio=1; word(b,0x217);
        for(unsigned j=i;j<i+512;j+=2) word(b,disk[j]+256*disk[j+1]);
        finish(b);
    }
    run(b,10000);
    if(!b.inserted) throw runtime_error("disk missing");
    check(b,disk,true);
    cout<<"PASS Disk605.dsk via HPS, 1600 sectors"<<endl;
    for(int i=0;i<(extended ? 150 : 36);i++) {
        run(b,5000000);
        cout<<ticks<<" ticks, CPU "<<int(b.cpu)<<" addr "<<hex<<b.addr<<dec
            <<" overlay "<<int(b.overlay)<<" reads "<<b.reads<<" writes "<<b.writes
            <<" frame "<<frames<<" mixed "<<mixed<<" screen "<<b.screen_writes
            <<" inserted "<<int(b.inserted)<<" motor "<<int(b.motor)<<" disk reads "<<b.disk_reads<<endl;
        if(extended && !b.inserted && !found) throw runtime_error("floppy ejected before boot");
        if(b.cpu && !b.overlay && b.writes>10000 && b.screen_writes>10000 &&
           mixed>3 && b.disk_reads>4096 &&
           (!extended || found)) {
            cout<<"PASS Mac Plus ROM, RAM, video and floppy staging"<<endl;
            b.final();
            return 0;
        }
    }
    throw runtime_error("boot timeout");
}
