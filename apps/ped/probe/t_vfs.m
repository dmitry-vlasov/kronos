MODULE t_vfs; (* 2026-11-24: VF alone loading the signs font -- the loader, or pedVG's context? *)
IMPORT VF;
IMPORT tty: Terminal;
BEGIN
  tty.print('t_vfs: VF initialised (ped_c.bmf loaded); now ped_signs.bmf\n');
  VF.make_font('ped_signs.bmf');
  tty.print('t_vfs: signs loaded, w %d h %d\n', VF.font^.w, VF.font^.h);
  VF.make_font('ped_c.bmf');
  tty.print('t_vfs: ped_c again, w %d h %d\n', VF.font^.w, VF.font^.h)
END t_vfs.
