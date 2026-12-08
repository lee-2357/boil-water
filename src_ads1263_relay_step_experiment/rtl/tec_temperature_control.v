`timescale 1ns/1ps
`default_nettype none
// ADC-independent supervisor around the PID/PWM/reporter from the old project.
module tec_temperature_control #(
    parameter integer CLK_HZ=50000000, BAUD=115200, PWM_HZ=1000,
    CONTROL_MS=500,
    KP_Q8=2560, KP_HIGH_Q8=400000, KI_Q8=13, KD_Q8=512,
    MAX_DUTY_PERMILLE=1000, SLEW_PER_PWM=2, REVERSE_OFF_MS=20,
    MIN_TEMP_MDEG=-20000, MAX_TEMP_MDEG=85000,
    SENSOR_TIMEOUT_MS=2000, GOOD_FRAMES_REQUIRED=3, REPORT_MS=500,
    RELAY_WINDOW_MS=20000, RELAY_MIN_PULSE_MS=1000, HOST_TIMEOUT_MS=3000
) (
    input wire clk, reset_n,
    input wire sample_event, sample_good, adc_ready, adc_fault,
    input wire signed [31:0] sample_temperature_mdeg,
    input wire [31:0] target_mdeg,
    input wire target_changed, run_valid, stop_valid, heartbeat_valid,
    output wire pc_uart_tx, r_pwm, l_pwm, r_en, l_en,
    output wire control_enable, heater_relay,
    output reg fault_latched,
    output reg [3:0] fault_code,
    input wire adc_event,
    input wire [7:0] adc_error_code,
    input wire cal_valid,
    input wire signed [31:0] cal_delta_mdeg
);
    localparam integer MS_DIV=CLK_HZ/1000;
    reg [31:0] ms_divider;
    wire ms_tick=(ms_divider==MS_DIV-1);
    always @(posedge clk) begin
        if(!reset_n || ms_tick) ms_divider<=0;
        else ms_divider<=ms_divider+1'b1;
    end
    reg signed [31:0] temperature_mdeg;
    reg [31:0] age_ms;
    reg [15:0] good_frames;
    reg have_sample;
    wire temp_in_range=($signed(sample_temperature_mdeg)>=MIN_TEMP_MDEG) &&
                       ($signed(sample_temperature_mdeg)<=MAX_TEMP_MDEG);
    wire sample_accepted=sample_event && sample_good && temp_in_range && !adc_fault;
    wire link_alive=have_sample && (age_ms<SENSOR_TIMEOUT_MS);
    reg armed;
    // Count distinct driver errors; a persistent not-ready condition is
    // sampled every 200 ms, never every FPGA clock. Good ADC events clear it.
    reg [3:0] adc_bad_count;
    reg [7:0] adc_previous_error;
    reg [7:0] adc_not_ready_ms;
    wire adc_good_event = adc_event && !adc_fault && adc_ready;
    wire adc_bad_event = adc_fault ||
        (have_sample && !adc_ready && ms_tick && adc_not_ready_ms==199);
    // Driver error code is held during recovery; ready-low checks use that
    // same code. FF identifies a ready-low anomaly with no driver code.
    wire [7:0] adc_current_error = adc_error_code!=0 ? adc_error_code : 8'hff;
    wire adc_trip = adc_bad_event && adc_bad_count>=9 &&
        adc_current_error==adc_previous_error;
    always @(posedge clk) begin
        if (!reset_n) begin adc_bad_count<=0; adc_not_ready_ms<=0; adc_previous_error<=0; end
        else begin
            if (adc_ready || !have_sample || adc_bad_event) adc_not_ready_ms<=0;
            else if(ms_tick) adc_not_ready_ms<=adc_not_ready_ms+1'b1;
            if (adc_good_event) begin adc_bad_count<=0; adc_previous_error<=0; end
            else if (adc_bad_event) begin
                adc_previous_error<=adc_current_error;
                if (adc_bad_count==0 || adc_current_error!=adc_previous_error)
                    adc_bad_count<=1;
                else if (adc_bad_count<10) adc_bad_count<=adc_bad_count+1'b1;
            end
        end
    end
    // HOST_TIMEOUT_MS/heartbeat_valid retained only for interface compatibility.
    wire sensor_ready = reset_n && !fault_latched && link_alive && !adc_trip && !(sample_event && (!sample_good || !temp_in_range)) &&
        (good_frames >= GOOD_FRAMES_REQUIRED);
    always @(posedge clk) begin
        if (!reset_n) armed<=0;
        else begin
            if (run_valid && sensor_ready) armed<=1;
            if (stop_valid || fault_latched) armed<=0;
        end
    end
    // First nine identical ADC anomalies retain the last valid measurement/output.
    // The tenth identical ADC anomaly gates drive immediately and latches F=3.
    assign control_enable = sensor_ready && armed && !stop_valid;
    // F=1 sensor stale, 2 temperature window, 3 ADC, 4 AO/RTD. No host watchdog.
    always @(posedge clk) begin
        if(!reset_n) begin
            temperature_mdeg<=0; age_ms<=SENSOR_TIMEOUT_MS; good_frames<=0;
            have_sample<=0; fault_latched<=0; fault_code<=0;
        end else begin
            if(ms_tick && age_ms<SENSOR_TIMEOUT_MS) age_ms<=age_ms+1'b1;
            if(sample_accepted) begin
                temperature_mdeg<=cal_valid ? (sample_temperature_mdeg+cal_delta_mdeg) : sample_temperature_mdeg;
                age_ms<=0; have_sample<=1;
                if(good_frames<GOOD_FRAMES_REQUIRED) good_frames<=good_frames+1'b1;
            end else if(cal_valid && link_alive && !fault_latched) begin
                temperature_mdeg<=temperature_mdeg+cal_delta_mdeg;
            end
            if(!fault_latched) begin
                if(adc_trip) begin
                    fault_latched<=1; fault_code<=3; good_frames<=0;
                end else if(sample_event && !sample_good) begin
                    fault_latched<=1; fault_code<=4; good_frames<=0;
                end else if(sample_event && !temp_in_range) begin
                    temperature_mdeg<=sample_temperature_mdeg;
                    fault_latched<=1; fault_code<=2; good_frames<=0;
                end else if(have_sample && ms_tick && age_ms>=SENSOR_TIMEOUT_MS-1 && !sample_accepted) begin
                    fault_latched<=1; fault_code<=1; good_frames<=0;
                end
            end
        end
    end
    reg [31:0] control_ms_counter;
    wire control_tick=ms_tick && (control_ms_counter==CONTROL_MS-1);
    always @(posedge clk) begin
        if(!reset_n) control_ms_counter<=0;
        else if(ms_tick) begin
            if(control_tick) control_ms_counter<=0;
            else control_ms_counter<=control_ms_counter+1'b1;
        end
    end
    // Signed deficit: a hot tank must never enter full-power mode.
    wire signed [32:0] deficit_mdeg = $signed({1'b0,target_mdeg}) -
        $signed({temperature_mdeg[31],temperature_mdeg});
    localparam FULL=0, DUAL_PID=1, BRIDGE_PID=2;
    reg [1:0] heat_mode;
    // Reevaluate on every accepted measurement, including a changed setpoint.
    // At or below 1.0 C deficit, the rod is off and only bridge PID runs.
    always @(posedge clk) begin
        if (!reset_n || !control_enable || target_changed) heat_mode<=BRIDGE_PID;
        else if (deficit_mdeg > 500) heat_mode<=FULL;
        else if (deficit_mdeg <= 200) heat_mode<=BRIDGE_PID;
        else if (deficit_mdeg >= 300 || heat_mode==FULL) heat_mode<=DUAL_PID;
    end
    wire actuator_enable = control_enable && !target_changed;
    // Switch from full-power (relay+bridge) to PID at 1.0 C deficit (<51 C) or 0.5 C deficit (>=51 C).
    wire signed [32:0] full_power_threshold_mdeg = target_mdeg < 32'd51000 ? 33'sd1000 : 33'sd500;
    // Guard combinationally against stale FULL mode on a newly warm sample.
    wire full_power = actuator_enable && heat_mode==FULL && deficit_mdeg>full_power_threshold_mdeg;
    // Select by target (not measured temperature): <51 C 50%, 51..<66 C 70%, >=66 C 100%.
    localparam integer BRIDGE_HW_LIMIT_PERMILLE = MAX_DUTY_PERMILLE<1000 ? MAX_DUTY_PERMILLE : 1000;
    localparam integer BRIDGE_MID_LIMIT_PERMILLE = MAX_DUTY_PERMILLE<700 ? MAX_DUTY_PERMILLE : 700;
    localparam integer BRIDGE_LOW_LIMIT_PERMILLE = MAX_DUTY_PERMILLE<500 ? MAX_DUTY_PERMILLE : 500;
    wire [15:0] bridge_limit_permille = target_mdeg>=32'd66000 ? BRIDGE_HW_LIMIT_PERMILLE :
        (target_mdeg>=32'd51000 ? BRIDGE_MID_LIMIT_PERMILLE : BRIDGE_LOW_LIMIT_PERMILLE);
    localparam integer RELAY_LIMIT_PERMILLE = MAX_DUTY_PERMILLE<500 ? MAX_DUTY_PERMILLE : 500;
    wire relay_pid_enable = full_power;
    wire signed [15:0] pid_command, bridge_applied, applied_command;
    tec_pid_fixed #(.KP_Q8(KP_Q8),.KP_HIGH_Q8(KP_HIGH_Q8),.KI_Q8(KI_Q8),
        .KD_Q8(KD_Q8),.LIMIT_PERMILLE(MAX_DUTY_PERMILLE),.CONTROL_MS(CONTROL_MS)) u_pid (
        .clk(clk),.reset_n(reset_n && !target_changed),
        .enable(actuator_enable && !full_power),.tick(control_tick),
        .target_mdeg(target_mdeg),
        .temperature_mdeg(temperature_mdeg),.command_permille(pid_command));
    // Heating only: stop heating immediately when measured temp > target temp or PID >= 0.
    wire over_target = (deficit_mdeg < 0);
    wire signed [15:0] heating_command = (!over_target && pid_command < 0) ? pid_command : 16'sd0;
    wire signed [15:0] bridge_command = full_power ? -$signed(bridge_limit_permille) :
        (heating_command < -$signed(bridge_limit_permille) ? -$signed(bridge_limit_permille) : heating_command);
    wire [15:0] heating_demand = RELAY_LIMIT_PERMILLE;
    wire [15:0] window_duty, relay_duty;
    wire window_on, bridge_r_pwm, bridge_l_pwm, bridge_r_en, bridge_l_en;
    heater_relay_window #(.WINDOW_MS(RELAY_WINDOW_MS),
        .MIN_PULSE_MS(RELAY_MIN_PULSE_MS),.LIMIT_PERMILLE(RELAY_LIMIT_PERMILLE)) u_relay (
        .clk(clk),.reset_n(reset_n),.enable(relay_pid_enable),.ms_tick(ms_tick),
        .requested_permille(heating_demand),.relay_on(window_on),.active_permille(window_duty));
    tec_bridge_pwm #(.CLK_HZ(CLK_HZ),.PWM_HZ(PWM_HZ),
        .LIMIT_PERMILLE(BRIDGE_HW_LIMIT_PERMILLE),.SLEW_PER_PERIOD(SLEW_PER_PWM),
        .REVERSE_OFF_MS(REVERSE_OFF_MS)) u_bridge (
        .clk(clk),.reset_n(reset_n),.enable(actuator_enable),
        .command_permille(bridge_command),.applied_permille(bridge_applied),
        .r_pwm(bridge_r_pwm),.l_pwm(bridge_l_pwm),.r_en(bridge_r_en),.l_en(bridge_l_en));
    assign heater_relay = window_on; // B16 active HIGH
    assign relay_duty = window_duty;
    assign applied_command = bridge_applied;
    assign r_pwm = bridge_r_pwm;
    assign l_pwm = bridge_l_pwm;
    assign r_en = bridge_r_en;
    assign l_en = bridge_l_en;
    wire [7:0] report_state=fault_latched ? "F" : (control_enable ? "R" : (sensor_ready ? "D" : "W"));
    tec_pc_reporter #(.CLK_HZ(CLK_HZ),.BAUD(BAUD),.REPORT_MS(REPORT_MS)) u_pc (
        .clk(clk),.reset_n(reset_n),.ms_tick(ms_tick),.temperature_mdeg(temperature_mdeg),
        .target_mdeg(target_mdeg),.applied_permille(applied_command),.status(report_state),.fault_code(fault_code),
        .relay_permille(relay_duty),.relay_on(heater_relay),.armed(armed),.tx(pc_uart_tx));
    // synthesis translate_off
    initial if(CLK_HZ%1000!=0 || CONTROL_MS<1 || SENSOR_TIMEOUT_MS<2 ||
        GOOD_FRAMES_REQUIRED<1 || GOOD_FRAMES_REQUIRED>65535)
        $fatal(1,"Invalid temperature control configuration");
    // synthesis translate_on
endmodule
`default_nettype wire
