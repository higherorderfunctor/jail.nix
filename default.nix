_:
let
  lib = import ./lib;
in
lib // { inherit lib; }
