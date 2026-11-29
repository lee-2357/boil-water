`timescale 1ns/1ps
module tb_adc_filter;
 reg clk=0; always #500 clk=~clk;
 reg rst=0, sample=0, ae=0, bad=0, ready=1, run=0;
 reg [7:0] ec=1;
 wire tx,rp,lp,re,le,en,relay,fault; wire [3:0] code;
 tec_temperature_control #(.CLK_HZ(1000000),.BAUD(100000),
 .GOOD_FRAMES_REQUIRED(1),.SENSOR_TIMEOUT_MS(2000)) dut(
 clk,rst,sample,1'b1,ready,bad,32'sd35000,32'd40000,
 1'b0,run,1'b0,1'b0,tx,rp,lp,re,le,en,relay,fault,code,ae,ec);
 integer n=0;
 task check; input c; input [511:0] msg;
 begin if(!c) $fatal(1,"FAIL %0s",msg); n=n+1; $display("PASS %0s",msg); end endtask
 task healthy;
 begin @(negedge clk); sample=1;ae=1; @(negedge clk);sample=0;ae=0;
 repeat(4) @(negedge clk); end endtask
 task anomaly;
 begin @(negedge clk); ae=1;bad=1; @(negedge clk); ae=0;bad=0;
 repeat(4) @(negedge clk); end endtask
 task reset;
 begin rst=0;ready=1;repeat(4) @(negedge clk);rst=1;healthy;
 run=1; @(negedge clk);run=0;repeat(5) @(negedge clk); end endtask
 initial begin
 reset;
 anomaly; check(!fault && en && relay && dut.adc_bad_count==1,"one error tolerated without stopping");
 anomaly; check(!fault && en && dut.adc_bad_count==2,"two errors tolerated");
 healthy; check(dut.adc_bad_count==0 && en,"healthy ADC clears streak");
 anomaly; anomaly; healthy; anomaly;
 check(!fault && dut.adc_bad_count==1,"separated errors do not accumulate");
 repeat(8) anomaly;
 check(!fault && dut.adc_bad_count==9,"nine identical errors are tolerated");
 anomaly; check(fault && code==3 && !relay && !re,"tenth identical error locks F3 and stops");
 healthy; check(fault && code==3,"good sample cannot clear latched fault");
 reset; ready=0; #199000000;
 check(!fault && en && dut.adc_bad_count==0,"ready low not counted on FPGA clocks");
 #2000000; check(!fault && en && dut.adc_bad_count==1,"ready low first 200ms check");
 repeat(8) #200000000;
 check(!fault && en && dut.adc_bad_count==9,"ready-low checks tolerate first nine events");
 #200000000; check(fault && code==3 && !relay,"tenth ready-low check locks F3");
 reset; ready=0; #201000000; ready=1; healthy;
 check(!fault && dut.adc_bad_count==0 && en,"recovery clears ready-low streak");
 reset; ready=0; anomaly; #201000000;
 check(!fault && dut.adc_bad_count==2,"error plus ready-low uses shared streak");
 ready=1; repeat(8) anomaly;
 check(fault && code==3,"mixed tenth same-code anomaly locks F3");
 reset; #2001000000;
 check(fault && code==1,"two-second valid-temperature timeout preserved");
 $display("ALL ADC FILTER TESTS PASSED: %0d checks",n); $finish;
 end
 initial begin #8000000000; $fatal(1,"timeout"); end
endmodule
