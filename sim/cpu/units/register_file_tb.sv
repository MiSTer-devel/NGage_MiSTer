// SPDX-License-Identifier: GPL-2.0-or-later
// Register-file inputs are D2's next tags. After the edge all four
// reads must include A, B then C, including repeated collisions.
module register_file_tb;
    bit clk, rst, wen;
    logic [5:0] wa,wb,wc,prev;
    logic [39:0] wm;
    logic [31:0] a,b,c;
    logic [5:0] rd[0:3];
    logic [3:0][5:0] row;
    logic [5:0] tag[0:3];
    always_ff @(posedge clk)for(int r=0;r<4;r++)tag[r]<=rd[r];
    wire [31:0] q[0:3];
    logic [31:0] model[0:39];
    integer writes=0, overlaps=0, held=0, i, n;
    always @(posedge clk) begin
        if(i%5==2)held<=held+1;
        if(!rst)begin
            writes<=writes+(wen&&wa<40 ? 1 : 0)+(wen&&wb<40 ? 1 : 0)+(wm!=0 ? 1 : 0);
            if(wen&&wa==wb&&wb==wc&&wm!=0)overlaps<=overlaps+1;
        end
    end
    arm925t_register_file dut (
        .i_clk(clk),.i_reset(rst),.i_wen(wen),
        .i_wr_addr_c(wm),.i_wr_index_a(wa),.i_wr_index_b(wb),
        .i_wr_data_a(a),.i_wr_data_b(b),.i_wr_data_c(c),
        .i_rd_row(row),.i_rd_addr_a(tag[0]),.i_rd_addr_b(tag[1]),.i_rd_addr_c(tag[2]),.i_rd_addr_d(tag[3]),
        .o_rd_data_a(q[0]),.o_rd_data_b(q[1]),.o_rd_data_c(q[2]),.o_rd_data_d(q[3]));
    initial begin
        prev=0;
        for(i=0;i<60000;i++)begin
            rst=i%4057<2;
            wen=($urandom&3)!=0;
            wa=i%5==0 ? prev : 6'($urandom%64);
            wb=i%4==0 ? wa : 6'($urandom%64);
            wc=(i%3==0 && wb<40) ? wb : 6'($urandom%40);
            wm=i%3==1 ? 0 : (40'd1<<wc);
            a=$urandom;b=$urandom;c=$urandom;
            if(i%5!=2)begin
                rd[0]=i%2==0 && wa<40 ? wa : 6'($urandom%40);
                rd[1]=i%2==0 && wb<40 ? wb : 6'($urandom%40);
                rd[2]=i%2==0 ? wc : 6'($urandom%40);
                rd[3]=prev;
            end
            // Launch unrelated rows when decode stalls. Ignore even
            // repeated speculative reads, including across a reset.
            for(n=0;n<4;n++) row[n]=i%5==2 ? 6'($urandom%40) : rd[n];
            prev=wc;
            #5;clk=1;
            if(rst) for(n=0;n<40;n++)model[n]=0;
            else begin
                if(wen&&wa<40)model[wa]=a;
                if(wen&&wb<40)model[wb]=b;
                if(wm!=0)model[wc]=c;
            end
            #4;
            for(n=0;n<4;n++)if(q[n]!==model[rd[n]])
                $fatal(1,"cycle %0d port %0d addr %0d got %x want %x",i,n,rd[n],q[n],model[rd[n]]);
            #1;clk=0;
        end
        if(writes<80000 || overlaps<2000 || held!=12000)
            $fatal(1,"insufficient write and collision coverage");
        $display("PASS %0d clocks, %0d writes, %0d same-target triples, %0d held reads",i,writes,overlaps,held);
        $finish;
    end
endmodule
