;; Every step of system.fnl must be the step machine.fnl takes when called.
{:policy "machine.fnl"
 ;; What the shipped policy keeps of the system's state.
 :state (fn [s]
          {:phase s.phase
           :n s.n
           :cap s.cap
           :next s.next
           :active s.active
           :completed s.completed
           :last s.last
           :unwind s.unwind})
 ;; The call the runtime makes for each input, or nil when it makes none.
 :call (fn [input before after]
         (case input.type
           :commit nil
           :resumed {:type :resumed :outcome input.outcome :index after.cursor}
           _ input))}
