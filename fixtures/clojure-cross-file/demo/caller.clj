(ns demo.caller
  (:require [demo.provider :as p]))
(defn run [x]
  (p/value x))
