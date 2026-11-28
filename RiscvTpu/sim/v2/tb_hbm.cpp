//=============================================================================
// tb_hbm.cpp -- WP4.3 HBM2e 简化接口自检
//
// 校验 tpu_hbm2e：
//   1) 地址交织：各写 1 行到 channel 0..3，ch_req 每通道 = 1；
//   2) 数据回环：写入后逐行读回，逐位相等；
//   3) 带宽口径：rd_bytes/wr_bytes = 64 × flit 数；
//   4) 反压：同一通道连续入队 QD 个读请求后，req_ready 拉低；
//   5) 读优先：通道被长读占用期间再入队"写 + 读"，长读完成后先服务读，
//      观察短读返回时 wr_done 仍为 0，随后补写数据才完成写。
//=============================================================================
#include "Vtpu_hbm2e.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_hbm2e *dut;
static int failures = 0;

static const int QD = 4;

static void tick() {
  dut->clk = 0;
  dut->eval();
  dut->clk = 1;
  dut->eval();
}

static void check(const char *name, uint64_t got, uint64_t exp) {
  if (got == exp)
    std::printf("  PASS %-34s = 0x%llx\n", name, (unsigned long long)got);
  else {
    std::printf("  FAIL %-34s got=0x%llx exp=0x%llx\n", name,
                (unsigned long long)got, (unsigned long long)exp);
    failures++;
  }
}

static uint32_t line_addr(int ch, int line) {
  return ((uint32_t)line << 10) | ((uint32_t)ch << 8);
}

static uint64_t pat_of(int ch, int line) {
  return 0x9E3779B97F4A7C15ULL ^ ((uint64_t)line << 17) ^
         ((uint64_t)ch << 3) ^ 0xABCDULL;
}

static void set_idle() {
  dut->req_valid = 0;
  dut->req_write = 0;
  dut->req_addr  = 0;
  dut->req_len   = 1;
  dut->req_tag   = 0;
  dut->rd_ready  = 0;
  dut->wr_data[0] = 0;
  dut->wr_strb   = 0;
  dut->wr_last   = 0;
  dut->wr_valid  = 0;
}

static void reset_dut() {
  set_idle();
  dut->rst_n = 0;
  for (int i = 0; i < 6; i++) tick();
  dut->rst_n = 1;
  tick();
}

// 入队一个请求（一次突发 = len 个 64 B flit），返回时已被接收
static void send_req(bool wr, uint32_t addr, int len, int tag) {
  for (;;) {
    dut->req_valid = 1;
    dut->req_write = wr ? 1 : 0;
    dut->req_addr  = addr;
    dut->req_len   = (uint8_t)len;
    dut->req_tag   = (uint8_t)tag;
    dut->eval();
    if (dut->req_ready) break;
    tick();
  }
  tick();                 // 接收沿
  dut->req_valid = 0;
  tick();
}

// 在写总线上送一个 flit（等待对应通道获得写授权）
static void send_wr_flit(uint64_t pat, bool last) {
  for (int i = 0; i < 16; i++)
    dut->wr_data[i] = (i & 1) ? (uint32_t)(pat >> 32) : (uint32_t)pat;
  dut->wr_strb  = ~0ULL;
  dut->wr_last  = last ? 1 : 0;
  dut->wr_valid = 1;
  for (;;) {
    dut->eval();
    if (dut->wr_ready) break;
    tick();
  }
  tick();                 // 数据被接收
  dut->wr_valid = 0;
  dut->wr_last  = 0;
  dut->eval();            // 末拍保留 wr_done 可见（不再多走一拍把它清掉）
}

// 接收一个完整读突发：把每拍数据填入 pats[0..max-1]，返回拍数
static int recv_burst(int max, uint64_t *pats, int &tag) {
  int beats = 0;
  dut->rd_ready = 1;
  for (int guard = 0; guard < 5000; guard++) {
    dut->eval();
    if (dut->rd_valid) {
      uint64_t lo = dut->rd_data[0];
      uint64_t hi = dut->rd_data[1];
      if (beats < max) pats[beats] = lo | (hi << 32);
      tag = dut->rd_tag;
      bool last = dut->rd_last;
      tick();
      beats++;
      if (last) break;
    } else {
      tick();
    }
  }
  dut->rd_ready = 0;
  return beats;
}

static uint64_t recv_one(int &tag) {
  uint64_t p[1] = {0};
  recv_burst(1, p, tag);
  return p[0];
}

static bool wait_wr_done(int maxc) {
  for (int c = 0; c < maxc; c++) {
    dut->eval();
    if (dut->wr_done) { tick(); return true; }
    tick();
  }
  return false;
}

static void write_line(int ch, int line, int tag) {
  send_req(true, line_addr(ch, line), 1, tag);
  send_wr_flit(pat_of(ch, line), true);
  if (!wait_wr_done(2000)) { std::printf("  FAIL wr_done timeout ch%d\n", ch); failures++; }
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  std::setvbuf(stdout, nullptr, _IONBF, 0);
  dut = new Vtpu_hbm2e;
  reset_dut();

  // ---------------------------------------------------------------- 1) 交织 + 写
  std::printf("[hbm] phase 1: interleave / write\n");
  for (int ch = 0; ch < 4; ch++) write_line(ch, 0, 0x8 + ch);
  for (int ch = 0; ch < 4; ch++)
    check("ch_req per channel = 1",
          (dut->ch_req >> (16 * ch)) & 0xFFFFu, 1u);
  check("wr_bytes = 4*64", dut->wr_bytes, 4 * 64);
  check("rd_bytes = 0", dut->rd_bytes, 0);

  // ---------------------------------------------------------------- 2) 读回
  std::printf("[hbm] phase 2: read-back\n");
  for (int ch = 0; ch < 4; ch++) {
    int tag = -1;
    send_req(false, line_addr(ch, 0), 1, 0xA + ch);
    uint64_t pat = recv_one(tag);
    check("read data", pat, pat_of(ch, 0));
    check("read tag", (uint64_t)tag, (uint64_t)(0xA + ch));
  }
  check("rd_bytes = 4*64", dut->rd_bytes, 4 * 64);

  // ---------------------------------------------------------------- 3) 突发
  std::printf("[hbm] phase 3: burst (4 flits)\n");
  send_req(true, line_addr(2, 4), 4, 0);
  for (int i = 0; i < 4; i++) {
    send_wr_flit(pat_of(2, 4 + i), i == 3);
  }
  if (!wait_wr_done(2000)) { std::printf("  FAIL burst wr_done timeout\n"); failures++; }
  send_req(false, line_addr(2, 4), 4, 0x5);
  {
    uint64_t p[4] = {0, 0, 0, 0};
    int tag = -1;
    int beats = recv_burst(4, p, tag);
    check("burst beats", (uint64_t)beats, 4u);
    check("burst tag", (uint64_t)tag, 0x5u);
    for (int i = 0; i < 4; i++)
      check("burst data", p[i], pat_of(2, 4 + i));
  }

  // ---------------------------------------------------------------- 4) 反压
  std::printf("[hbm] phase 4: backpressure\n");
  for (int i = 0; i < QD; i++) write_line(1, 100 + i, 0);
  uint64_t wr_before = dut->wr_bytes;
  // 同一通道连续入队 QD 个读请求
  for (int i = 0; i < QD; i++) send_req(false, line_addr(1, 100 + i), 1, i);
  // 第 QD+1 个应立即被反压
  dut->req_valid = 1;
  dut->req_write = 0;
  dut->req_addr  = line_addr(1, 200);
  dut->req_len   = 1;
  dut->req_tag   = 0;
  dut->eval();
  check("req_ready low when full", dut->req_ready ? 1u : 0u, 0u);
  dut->req_valid = 0;
  dut->eval();
  // 排空 4 个读
  for (int i = 0; i < QD; i++) {
    int tag = -1;
    check("bp data", recv_one(tag), pat_of(1, 100 + i));
  }
  check("wr_bytes unchanged", dut->wr_bytes, wr_before);

  // ---------------------------------------------------------------- 5) 读优先
  std::printf("[hbm] phase 5: read priority\n");
  for (int i = 0; i < 8; i++) write_line(3, 300 + i, 0);   // 长读源
  write_line(3, 200, 0);                                   // 短读源
  uint64_t wr_mark = dut->wr_bytes;

  send_req(false, line_addr(3, 300), 8, 0x7);              // 占用通道的长读
  send_req(true,  line_addr(3, 201), 1, 0);                // 排队写
  send_req(false, line_addr(3, 200), 1, 0x3);              // 排队读
  {                                                        // 收长读（8 拍）
    uint64_t p[8] = {0};
    int tag = -1;
    int beats = recv_burst(8, p, tag);
    check("long read beats", (uint64_t)beats, 8u);
    for (int i = 0; i < 8; i++)
      check("long read data", p[i], pat_of(3, 300 + i));
    check("long read tag", (uint64_t)tag, 0x7u);
  }
  int stag = -1;
  uint64_t spat = recv_one(stag);                          // 短读应先于写
  check("short read data", spat, pat_of(3, 200));
  check("short read tag", (uint64_t)stag, 0x3u);
  check("write not done yet", dut->wr_done ? 1u : 0u, 0u);

  send_wr_flit(pat_of(3, 201), true);                      // 补写数据
  if (!wait_wr_done(2000)) { std::printf("  FAIL priority wr_done timeout\n"); failures++; }
  check("wr_bytes +64", dut->wr_bytes, wr_mark + 64);

  std::printf("[hbm] %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
