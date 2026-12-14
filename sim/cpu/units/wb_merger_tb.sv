// SPDX-License-Identifier: GPL-3.0-or-later
// The two clients drive independent registered requests. Check every beat
// against its client, including a waiting contender and a zero-gap handoff.
module wb_merger_case #(parameter int I_BYTES=16, D_BYTES=16)(output bit done);
    bit clk, reset, c, d, we, ack, err;
    logic [31:0] ca, da, payload;
    logic [2:0] ci, di;
    logic [1:0] cb, db;
    logic [3:0] enables;
    wire code_ack, code_err, data_ack, data_err, owner, safe, cyc, stb, wr;
    wire [31:0] address, data;
    wire [3:0] lanes;
    wire [2:0] cti;
    wire [1:0] bte;

    arm925t_wb_merger #(.CODE_CACHE_LINE(I_BYTES),.DATA_CACHE_LINE(D_BYTES)) dut (
        .i_clk(clk),.i_reset(reset),
        .i_c_wb_stb(c),.i_c_wb_cyc(c),.i_c_wb_wen(1'b0),.i_c_wb_sel(4'hf),
        .i_c_wb_dat(32'd0),.i_c_wb_adr(ca),.i_c_wb_cti(ci),.i_c_wb_bte(cb),
        .i_d_wb_stb(d),.i_d_wb_cyc(d),.i_d_wb_wen(we),.i_d_wb_sel(enables),
        .i_d_wb_dat_ff(payload),.i_d_wb_adr(da),.i_d_wb_cti(di),.i_d_wb_bte(db),
        .o_c_wb_ack(code_ack),.o_c_wb_err(code_err),.o_c_wb_no_late_error(safe),
        .o_d_wb_ack(data_ack),.o_d_wb_err(data_err),.o_dbg_data_owner(owner),
        .o_wb_cyc(cyc),.o_wb_stb(stb),.o_wb_wen(wr),.o_wb_sel(lanes),
        .o_wb_dat(data),.o_wb_adr(address),.o_wb_cti(cti),.o_wb_bte(bte),
        .i_wb_ack(ack),.i_wb_err(err),.i_wb_no_late_error(ack));

    task automatic tick;
        #1; clk=1; #1; clk=0;
    endtask

    task automatic beat(input bit is_data, input int waits, input bit fault);
        for (int n=0; n<=waits; n++) begin
            ack=n==waits&&!fault;
            err=n==waits&&fault;
            #1;
            assert (cyc&&stb&&owner==is_data)
                else $fatal(1,"Unexpected grant or burst bubble");
            assert ({address,cti,bte,wr,lanes,data}==(is_data ?
                {da,di,db,we,enables,payload} : {ca,ci,cb,1'b0,4'hf,32'd0}))
                else $fatal(1,"Burst payload, address or last flag changed");
            assert ({code_ack,data_ack,code_err,data_err,safe}==
                {!is_data&&(ack||err),is_data&&(ack||err),!is_data&&err,is_data&&err,!is_data&&ack})
                else $fatal(1,"Response reached the wrong cache");
            tick();
            ack=0;err=0;
        end
    endtask

    initial begin
        for (int first=0; first<4; first++) begin
            c=0;d=0;reset=1;tick();reset=0;
            assert (!cyc&&!stb);
            // A fetch wins the initial tie. Keep a full line write pending.
            c=1;d=1;we=1;enables=15;
            ca=32'h1fc0+(I_BYTES==16 ? 4*first : 0);
            cb=I_BYTES==16 ? 1 : 0; ci=2;
            da=32'h2fc0;db=0;di=2;payload=32'h12340000;
            tick();
            for (int i=0; i<I_BYTES/4; i++) begin
                ca=32'h1fc0+4*((i+(I_BYTES==16 ? first : 0))%(I_BYTES/4));
                ci=i==I_BYTES/4-1 ? 7 : 2;
                beat(0,i%3,0);
            end
            // The next fetch and a byte write each contend with the other port.
            ca=32'h3030;cb=0;ci=7;
            for (int i=0; i<D_BYTES/4; i++) begin
                da=32'h2fc0+4*i;payload=32'h12340000+i;
                di=i==D_BYTES/4-1 ? 7 : 2;
                beat(1,first==0 ? 0 : (i+first)%4,0);
            end
            da=32'h4444;di=7;enables=4'b0001<<first;payload=32'habcd;
            beat(0,2,first==1);
            c=0;
            beat(1,1,first==2);
            d=0;
            assert (!cyc&&!stb) else $fatal(1,"Replayed a completed request");
            // Read a D line with no competition. Reset must kill a live beat.
            we=0;d=1;enables=15;
            da=32'h5fc0+(D_BYTES==16 ? 4*first : 0);
            db=D_BYTES==16 ? 1 : 0;di=2;
            tick();
            for (int i=0; i<D_BYTES/4; i++) begin
                da=32'h5fc0+4*((i+(D_BYTES==16 ? first : 0))%(D_BYTES/4));
                di=i==D_BYTES/4-1 ? 7 : 2;
                beat(1,i==1 ? 3 : 0,0);
            end
            d=0;c=1;tick();
            assert (cyc&&stb&&!owner);
            reset=1;tick();
            assert (!cyc&&!stb);
        end
        done=1;
    end
endmodule

module wb_merger_tb;
    wire [2:0] done;
    wb_merger_case #(.I_BYTES(16),.D_BYTES(16)) both(done[0]);
    wb_merger_case #(.I_BYTES(32),.D_BYTES(16)) wide_i(done[1]);
    wb_merger_case #(.I_BYTES(16),.D_BYTES(32)) wide_d(done[2]);
    initial begin
        wait (&done);
        $display("Bus grants, bursts, wrap order, write lanes, errors and reset passed");
        $finish;
    end
endmodule
